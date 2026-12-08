package dev.si.dcimgrid;

import android.Manifest;
import android.app.AppOpsManager;
import android.content.ContentProviderClient;
import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.ProviderInfo;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.ParcelFileDescriptor;
import android.os.Process;
import android.provider.MediaStore;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructStat;
import android.util.Size;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileReader;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;

/**
 * One-shot "full probe" collection for the SI / DCIMGrid read-failure case.
 *
 * Everything is executed from a background thread, every section is guarded by
 * try/catch so one failure never stops the remaining sections. Each report line
 * is emitted through {@link ProbeLog} (logcat + UTF-8 file).
 */
final class FullProbe {

    interface Callback {
        void onStarted(String file);

        void onProgress(String msg);

        void onDone(String summary, String file);
    }

    private static final int MAX_SCAN = 200;
    private static final long READ_CAP = 2L * 1024L * 1024L;
    private static final Size THUMB_SIZE = new Size(360, 360);

    // MediaStore 真实列名（照 AOSP 常量）：_size（不是 size）、datetaken（不是 date_taken）。
    // 按 URI 类型拆分：只有 file/去重 URI 有 media_type；Images URI 不接受 media_type 投影/选择。
    private static final String[] FILES_FULL_COLS = {
            "_id", "_data", "relative_path", "volume_name", "media_type",
            "is_pending", "is_trashed", "owner_package_name", "_display_name",
            "mime_type", "_size", "width", "height", "date_added",
            "datetaken", "orientation"
    };
    private static final String[] IMAGES_FULL_COLS = {
            "_id", "_data", "relative_path", "volume_name",
            "is_pending", "is_trashed", "owner_package_name", "_display_name",
            "mime_type", "_size", "width", "height", "date_added",
            "datetaken", "orientation"
    };

    private static final String[] PICK_COLS = {
            "_id", "_data", "media_type", "relative_path", "_display_name"
    };

    private static final String[] MOUNT_KEYS = {
            "/storage/emulated", "/mnt/user", "/Android/data", "/DCIM", "/data/media"
    };

    private final Context ctx;
    private final ContentResolver cr;
    private final ProbeLog log;
    private final Callback cb;
    private final String reason;
    private final String ts;
    private final String pkg;
    private final int uid;

    private int qTotal;
    private int qOk;
    private long qRows;

    private int openTotal;
    private int openOk;
    private int thumbTotal;
    private int thumbOk;
    private int directTotal;
    private int directOk;

    private String writeResult = "SKIP";

    // G 分身/隔离矩阵 → CLONE| 汇总行
    private int gUser;
    private boolean gClone;
    private int gDcimFiles = -1;
    private int gPicturesFiles = -1;
    private int gMediaRows = -1;
    private int gOpenOk;
    private int gOpenAttempts;
    private final List<Long> gPrimaryIds = new ArrayList<Long>();
    private String gFirstImagePath;

    private FullProbe(Context ctx, ProbeLog log, Callback cb, String reason, String ts) {
        this.ctx = ctx;
        this.cr = ctx.getContentResolver();
        this.log = log;
        this.cb = cb;
        this.reason = reason;
        this.ts = ts;
        this.pkg = ctx.getPackageName();
        this.uid = Process.myUid();
        this.gUser = this.uid / 100000;
        this.gClone = this.gUser != 0;
    }

    static void run(Context ctx, String reason, Callback cb) {
        String ts = new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(new Date());
        ProbeLog log = new ProbeLog(ctx, ts);
        new FullProbe(ctx.getApplicationContext(), log, cb, reason, ts).execute();
    }

    private void execute() {
        String summary = "SUMMARY|query=0/0|open=0/0|thumb=0/0|direct=0/0|write=SKIP";
        try {
            cb.onStarted(log.path());
            line("START|" + iso());
            line("REASON|" + esc(reason));
            line("SDK|" + Build.VERSION.SDK_INT);
            line("RELEASE|" + esc(Build.VERSION.RELEASE));
            line("CODENAME|" + esc(Build.VERSION.CODENAME));
            line("INCREMENTAL|" + esc(Build.VERSION.INCREMENTAL));
            line("SECURITY_PATCH|" + esc(Build.VERSION.SECURITY_PATCH));
            line("BRAND|" + esc(Build.BRAND));
            line("MANUFACTURER|" + esc(Build.MANUFACTURER));
            line("MODEL|" + esc(Build.MODEL));
            line("DEVICE|" + esc(Build.DEVICE));
            line("TAGS|" + esc(Build.TAGS));
            line("TYPE|" + esc(Build.TYPE));
            line("FINGERPRINT|" + esc(trunc(Build.FINGERPRINT, 300)));
            line("PKG|" + esc(pkg));
            line("UID|" + uid);
            line("PID|" + Process.myPid());
            line("TARGET_SDK|" + targetSdk());
            line("VERSION_CODE|" + versionCode());
            line("VERSION_NAME|" + esc(versionName()));
            line("FILE|primary=" + esc(log.path()));
            line("FILE|mirror=" + esc(log.mirrorPath() == null ? "none" : log.mirrorPath()));
            if (log.note() != null) {
                line("FILE|note=" + esc(log.note()));
            }

            progress("A 身份/权限");
            testA();
            progress("B mount");
            testB();
            progress("C query 矩阵");
            testC();
            progress("D open 矩阵");
            testD();
            progress("E 写测试");
            testE();
            progress("G 分身/SI 矩阵");
            testG();
        } catch (Throwable t) {
            line("TEST|FATAL|" + fmt(t));
        } finally {
            summary = "SUMMARY|query=" + qOk + "/" + qTotal
                    + "|open=" + openOk + "/" + openTotal
                    + "|thumb=" + thumbOk + "/" + thumbTotal
                    + "|direct=" + directOk + "/" + directTotal
                    + "|write=" + writeResult;
            try {
                line(summary);
                line("CLONE|uid=" + uid + "|user=" + gUser + "|is_clone=" + gClone
                        + "|dcim_files=" + gDcimFiles
                        + "|pictures_files=" + gPicturesFiles
                        + "|media_rows=" + gMediaRows
                        + "|media_open_ok=" + gOpenOk + "/3");
                line("DONE|file=" + esc(log.path()));
            } catch (Throwable t) {
                // ProbeLog itself is exception-safe; nothing useful left to do.
            }
            log.close();
            cb.onDone(summary, log.path());
        }
    }

    private void line(String s) {
        log.line(s);
    }

    private void progress(String msg) {
        cb.onProgress(msg + " · lines=" + log.lines());
    }

    private String targetSdk() {
        try {
            return String.valueOf(ctx.getApplicationInfo().targetSdkVersion);
        } catch (Throwable t) {
            return "ERR:" + t.getClass().getSimpleName();
        }
    }

    private String versionCode() {
        try {
            PackageInfo pi = ctx.getPackageManager().getPackageInfo(pkg, 0);
            return String.valueOf(pi.getLongVersionCode());
        } catch (Throwable t) {
            return "ERR:" + t.getClass().getSimpleName();
        }
    }

    private String versionName() {
        try {
            PackageInfo pi = ctx.getPackageManager().getPackageInfo(pkg, 0);
            return String.valueOf(pi.versionName);
        } catch (Throwable t) {
            return "ERR:" + t.getClass().getSimpleName();
        }
    }

    // ------------------------------------------------------------------ A
    private void testA() {
        line("TEST|A|begin");
        try {
            line("TEST|A|isExternalStorageManager|" + Environment.isExternalStorageManager());
        } catch (Throwable t) {
            line("TEST|A|isExternalStorageManager|ERR|ex=" + fmt(t));
        }

        checkPerm("READ_MEDIA_IMAGES", Manifest.permission.READ_MEDIA_IMAGES);
        if (Build.VERSION.SDK_INT >= 34) {
            checkPerm("READ_MEDIA_VISUAL_USER_SELECTED",
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED);
        } else {
            line("TEST|A|perm|READ_MEDIA_VISUAL_USER_SELECTED|n/a|sdk=" + Build.VERSION.SDK_INT);
        }
        checkPerm("READ_EXTERNAL_STORAGE", Manifest.permission.READ_EXTERNAL_STORAGE);
        checkPerm("WRITE_EXTERNAL_STORAGE", Manifest.permission.WRITE_EXTERNAL_STORAGE);
        checkPerm("MANAGE_EXTERNAL_STORAGE", Manifest.permission.MANAGE_EXTERNAL_STORAGE);
        checkPerm("ACCESS_MEDIA_LOCATION", Manifest.permission.ACCESS_MEDIA_LOCATION);

        AppOpsManager aom = null;
        try {
            aom = (AppOpsManager) ctx.getSystemService(Context.APP_OPS_SERVICE);
        } catch (Throwable t) {
            line("TEST|A|appops|service=ERR|ex=" + fmt(t));
        }
        String[] ops = {
                "android:read_media_images",
                "android:read_external_storage",
                "android:manage_external_storage",
                "android:legacy_storage"
        };
        for (String op : ops) {
            if (aom == null) {
                line("TEST|A|appops|op=" + op + "|mode=ERR|name=no-service");
                continue;
            }
            try {
                int mode = aom.unsafeCheckOpNoThrow(op, uid, pkg);
                line("TEST|A|appops|op=" + op + "|mode=" + mode
                        + "|name=" + modeName(mode));
            } catch (Throwable t) {
                line("TEST|A|appops|op=" + op + "|mode=ERR|ex=" + fmt(t));
            }
        }
        line("TEST|A|end");
    }

    private void checkPerm(String label, String permission) {
        try {
            int r = ctx.checkSelfPermission(permission);
            line("TEST|A|perm|" + label + "|permission=" + permission
                    + "|granted=" + (r == PackageManager.PERMISSION_GRANTED)
                    + "|code=" + r);
        } catch (Throwable t) {
            line("TEST|A|perm|" + label + "|permission=" + permission
                    + "|granted=ERR|ex=" + fmt(t));
        }
    }

    private static String modeName(int mode) {
        switch (mode) {
            case AppOpsManager.MODE_ALLOWED:
                return "MODE_ALLOWED";
            case AppOpsManager.MODE_IGNORED:
                return "MODE_IGNORED";
            case AppOpsManager.MODE_ERRORED:
                return "MODE_ERRORED";
            case AppOpsManager.MODE_DEFAULT:
                return "MODE_DEFAULT";
            case AppOpsManager.MODE_FOREGROUND:
                return "MODE_FOREGROUND";
            default:
                return "MODE_UNKNOWN";
        }
    }

    // ------------------------------------------------------------------ B
    private void testB() {
        line("TEST|B|begin");
        int total = 0;
        int matched = 0;
        BufferedReader br = null;
        try {
            br = new BufferedReader(new FileReader("/proc/self/mountinfo"));
            String l;
            while ((l = br.readLine()) != null) {
                total++;
                if (total > 4000) {
                    break;
                }
                if (containsAny(l, MOUNT_KEYS)) {
                    matched++;
                    if (matched <= 200) {
                        line("TEST|B|mount|" + esc(trunc(l, 2600)));
                    }
                }
            }
        } catch (Throwable t) {
            line("TEST|B|mountinfo|res=ERR|ex=" + fmt(t));
        } finally {
            if (br != null) {
                try {
                    br.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|B|mountinfo|total=" + total + "|matched=" + matched
                + "|logged=" + Math.min(matched, 200));

        statPath("emulated-0", "/storage/emulated/0");
        statPath("dcim", "/storage/emulated/0/DCIM");
        statPath("dcim-camera", "/storage/emulated/0/DCIM/Camera");
        statPath("app-android-data", "/storage/emulated/0/Android/data/" + pkg);
        statPath("mnt-user-dcim", "/mnt/user/0/emulated/0/DCIM");
        statPath("data-media-dcim", "/data/media/0/DCIM");
        statPath("mnt-user-root", "/mnt/user/0/emulated/0");

        try {
            File ext = ctx.getExternalFilesDir(null);
            if (ext != null) {
                statPath("app-ext-files", ext.getAbsolutePath());
            } else {
                line("TEST|B|path|app-ext-files|path=null");
            }
        } catch (Throwable t) {
            line("TEST|B|path|app-ext-files|ERR|ex=" + fmt(t));
        }
        line("TEST|B|end");
    }

    private void statPath(String tag, String path) {
        StringBuilder sb = new StringBuilder("TEST|B|path|")
                .append(tag).append("|path=").append(esc(path));
        try {
            StructStat st = Os.stat(path);
            sb.append("|stat=OK")
                    .append("|dev=").append(st.st_dev)
                    .append("|ino=").append(st.st_ino)
                    .append("|uid=").append(st.st_uid)
                    .append("|gid=").append(st.st_gid)
                    .append("|mode=0").append(Integer.toOctalString(st.st_mode & 07777))
                    .append("|size=").append(st.st_size);
        } catch (Throwable t) {
            sb.append("|stat=ERR|ex=").append(fmt(t));
        }
        sb.append(fileFacts(new File(path)));
        line(sb.toString());
    }

    private static String fileFacts(File f) {
        StringBuilder sb = new StringBuilder();
        String exists;
        String canRead;
        String canWrite;
        String isDir;
        String length;
        String canonical;
        try {
            exists = String.valueOf(f.exists());
        } catch (Throwable t) {
            exists = simpleErr(t);
        }
        try {
            canRead = String.valueOf(f.canRead());
        } catch (Throwable t) {
            canRead = simpleErr(t);
        }
        try {
            canWrite = String.valueOf(f.canWrite());
        } catch (Throwable t) {
            canWrite = simpleErr(t);
        }
        try {
            isDir = String.valueOf(f.isDirectory());
        } catch (Throwable t) {
            isDir = simpleErr(t);
        }
        try {
            length = String.valueOf(f.length());
        } catch (Throwable t) {
            length = simpleErr(t);
        }
        try {
            canonical = f.getCanonicalPath();
        } catch (Throwable t) {
            canonical = simpleErr(t);
        }
        sb.append("|exists=").append(exists)
                .append("|canRead=").append(canRead)
                .append("|canWrite=").append(canWrite)
                .append("|isDirectory=").append(isDir)
                .append("|length=").append(length)
                .append("|absolute=").append(esc(f.getAbsolutePath()))
                .append("|canonical=").append(esc(canonical));
        return sb.toString();
    }

    // ------------------------------------------------------------------ C
    private void testC() {
        line("TEST|C|begin");
        List<UriDef> uris = new ArrayList<UriDef>();
        uris.add(new UriDef("files-external",
                MediaStore.Files.getContentUri("external"), false));
        uris.add(new UriDef("files-external-primary",
                MediaStore.Files.getContentUri("external_primary"), false));
        uris.add(new UriDef("files-volume-external",
                MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL), false));
        uris.add(new UriDef("files-volume-external-primary",
                MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), false));
        uris.add(new UriDef("images-external",
                MediaStore.Images.Media.getContentUri("external"), true));
        uris.add(new UriDef("images-external-primary",
                MediaStore.Images.Media.getContentUri("external_primary"), true));
        uris.add(new UriDef("images-external-content-uri",
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true));

        // 探针自检：用“合法列 + 合法选择”各查一次，把探针自身列名错误先暴露出来
        // （不参与 SUMMARY 分母，避免把探针 bug 混进 provider 证据）。
        probeSelfCheck("files", MediaStore.Files.getContentUri("external_primary"),
                FILES_FULL_COLS, "media_type=1");
        probeSelfCheck("images", MediaStore.Images.Media.getContentUri("external_primary"),
                IMAGES_FULL_COLS, "mime_type LIKE 'image/%'");

        List<Sel> selsCommon = new ArrayList<Sel>();
        selsCommon.add(new Sel("null", null));
        selsCommon.add(new Sel("rel-dcim", "relative_path LIKE 'DCIM%'"));
        selsCommon.add(new Sel("data-storage-dcim",
                "_data LIKE '/storage/emulated/0/DCIM/%'"));
        selsCommon.add(new Sel("data-null", "_data IS NULL"));
        selsCommon.add(new Sel("rel-null", "relative_path IS NULL"));
        selsCommon.add(new Sel("data-mnt-dcim",
                "_data LIKE '/mnt/user/0/emulated/0/DCIM/%'"));

        List<Sel> selsFiles = new ArrayList<Sel>(selsCommon);
        selsFiles.add(new Sel("media-type-image", "media_type=1"));

        List<Sel> selsImages = new ArrayList<Sel>(selsCommon);
        selsImages.add(new Sel("mime-image", "mime_type LIKE 'image/%'"));

        int combos = 0;
        for (UriDef ud : uris) {
            combos += 3 * (ud.image ? selsImages.size() : selsFiles.size());
        }
        line("TEST|C|matrix|uris=" + uris.size() + "|projections=3"
                + "|selections=files:" + selsFiles.size()
                + ",images:" + selsImages.size()
                + "|combos=" + combos + "|maxScan=" + MAX_SCAN);

        int done = 0;
        for (UriDef ud : uris) {
            List<Sel> sels = ud.image ? selsImages : selsFiles;
            List<Proj> projs = new ArrayList<Proj>();
            projs.add(new Proj("null", null));
            projs.add(new Proj("_id", new String[]{"_id"}));
            projs.add(new Proj("full", ud.image ? IMAGES_FULL_COLS : FILES_FULL_COLS));
            for (Proj p : projs) {
                for (Sel s : sels) {
                    queryOne(ud, p, s);
                    done++;
                }
            }
            cb.onProgress("C query " + done + "/" + combos
                    + " · ok=" + qOk + " · lines=" + log.lines());
        }

        progress("C provider client / bundle");
        providerClientQuery("client-files-dcim",
                MediaStore.Files.getContentUri("external_primary"),
                FILES_FULL_COLS, "relative_path LIKE 'DCIM%'", "_id DESC");
        providerClientQuery("client-images-images",
                MediaStore.Images.Media.getContentUri("external"),
                IMAGES_FULL_COLS, null, "_id DESC");

        Bundle b1 = new Bundle();
        b1.putString(ContentResolver.QUERY_ARG_SQL_SELECTION, "relative_path LIKE ?");
        b1.putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                new String[]{"DCIM%"});
        b1.putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "_id DESC");
        if (Build.VERSION.SDK_INT >= 30) {
            b1.putInt(ContentResolver.QUERY_ARG_LIMIT, MAX_SCAN);
        }
        bundleQuery("bundle-files-dcim",
                MediaStore.Files.getContentUri("external_primary"), FILES_FULL_COLS, b1);

        Bundle b2 = new Bundle();
        b2.putString(ContentResolver.QUERY_ARG_SQL_SELECTION, "mime_type LIKE ?");
        b2.putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                new String[]{"image/%"});
        if (Build.VERSION.SDK_INT >= 30) {
            b2.putInt(ContentResolver.QUERY_ARG_LIMIT, MAX_SCAN);
        }
        bundleQuery("bundle-images-primary",
                MediaStore.Images.Media.getContentUri("external_primary"),
                IMAGES_FULL_COLS, b2);
        line("TEST|C|end");
    }

    // 探针自检：用已知合法列/选择各查一次；失败直接说明是探针自身列名/语法问题。
    private void probeSelfCheck(String tag, Uri uri, String[] cols, String sel) {
        int count = -1;
        boolean ok = false;
        String err = "none";
        Cursor c = null;
        try {
            c = cr.query(uri, cols, sel, null, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                ok = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
            }
        } catch (Throwable t) {
            err = fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|C|selfcheck|tag=" + tag + "|proj=full|sel=" + esc(sel)
                + "|count=" + count + "|res=" + (ok ? "OK" : "FAIL")
                + "|self=" + (ok ? "none" : selfError(err)) + "|ex=" + err);
    }

    // 探针自身错误（非法列名/非法 selection token）与 provider/SI 失败分开标记。
    private static String selfError(String err) {
        if (err == null) {
            return "none";
        }
        String e = err.toLowerCase(Locale.US);
        if (e.contains("invalid column") || e.contains("no such column")
                || e.contains("invalid token") || e.contains("syntax error")) {
            return "probe-self";
        }
        return "none";
    }

    private void queryOne(UriDef ud, Proj p, Sel s) {
        qTotal++;
        int count = -1;
        int rows = 0;
        int dataNull = 0;
        int dataStorage = 0;
        int dataMnt = 0;
        int dataMedia = 0;
        int dataOther = 0;
        int relNull = 0;
        TreeMap<Integer, Integer> types = new TreeMap<Integer, Integer>();
        String err = "none";
        boolean returned = false;
        Cursor c = null;
        try {
            c = cr.query(ud.uri, p.cols, s.sel, null, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                returned = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
                int cols = c.getColumnCount();
                while (rows < MAX_SCAN) {
                    boolean moved;
                    try {
                        moved = c.moveToNext();
                    } catch (Throwable t) {
                        err = "moveToNext:" + fmt(t);
                        break;
                    }
                    if (!moved) {
                        break;
                    }
                    rows++;
                    String data = colString(c, "_data");
                    String rel = colString(c, "relative_path");
                    int mt = colInt(c, "media_type", -999);
                    if (data == null) {
                        dataNull++;
                    } else if (data.startsWith("/storage/")) {
                        dataStorage++;
                    } else if (data.startsWith("/mnt/")) {
                        dataMnt++;
                    } else if (data.startsWith("/data/media")) {
                        dataMedia++;
                    } else {
                        dataOther++;
                    }
                    if (rel == null) {
                        relNull++;
                    }
                    if (mt != -999) {
                        Integer n = types.get(mt);
                        types.put(mt, n == null ? 1 : n + 1);
                    }
                    if (rows <= 3) {
                        line(rowLine(ud.tag, p.tag, s.tag, rows, c, cols));
                    }
                }
            }
        } catch (Throwable t) {
            err = "query:" + fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (returned) {
            qOk++;
            qRows += rows;
        }
        line("TEST|C|query|" + ud.tag + "|proj=" + p.tag + "|sel=" + s.tag
                + "|uri=" + esc(ud.uri.toString())
                + "|count=" + count
                + "|rows=" + rows
                + "|data_null=" + dataNull
                + "|data_storage=" + dataStorage
                + "|data_mnt=" + dataMnt
                + "|data_datamedia=" + dataMedia
                + "|data_other=" + dataOther
                + "|rel_null=" + relNull
                + "|media_types=" + esc(mapString(types))
                + "|res=" + (returned ? "OK" : "FAIL")
                + "|self=" + (returned ? "none" : selfError(err))
                + "|ex=" + err);
    }

    private static String rowLine(String ut, String pt, String st, int n,
                                  Cursor c, int cols) {
        StringBuilder sb = new StringBuilder("TEST|C|row|")
                .append(ut).append('|').append(pt).append('|').append(st)
                .append("|n=").append(n);
        for (int i = 0; i < cols; i++) {
            String name = "?";
            String val = "?";
            try {
                name = c.getColumnName(i);
            } catch (Throwable t) {
                name = "col" + i;
            }
            try {
                val = c.isNull(i) ? "null" : c.getString(i);
            } catch (Throwable t) {
                val = "<ERR:" + t.getClass().getSimpleName() + ">";
            }
            sb.append('|').append(esc(name)).append('=')
                    .append(esc(trunc(val, 160)));
        }
        return sb.toString();
    }

    private void providerClientQuery(String tag, Uri uri, String[] proj,
                                     String sel, String sort) {
        qTotal++;
        int count = -1;
        int rows = 0;
        String first = "none";
        String err = "none";
        boolean ok = false;
        ContentProviderClient client = null;
        try {
            client = cr.acquireContentProviderClient("media");
            if (client == null) {
                err = "client=null";
            } else {
                Cursor c = null;
                try {
                    c = client.query(uri, proj, sel, null, sort);
                    if (c == null) {
                        err = "cursor=null";
                    } else {
                        ok = true;
                        try {
                            count = c.getCount();
                        } catch (Throwable t) {
                            err = "getCount:" + fmt(t);
                        }
                        if (c.moveToFirst()) {
                            rows = 1;
                            first = "id=" + colString(c, "_id")
                                    + ",data=" + colString(c, "_data")
                                    + ",rel=" + colString(c, "relative_path");
                            while (rows < MAX_SCAN && c.moveToNext()) {
                                rows++;
                            }
                        }
                    }
                } finally {
                    if (c != null) {
                        try {
                            c.close();
                        } catch (Throwable ignored) {
                        }
                    }
                }
            }
        } catch (Throwable t) {
            err = fmt(t);
        } finally {
            if (client != null) {
                try {
                    client.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            qOk++;
            qRows += rows;
        }
        line("TEST|C|client|" + tag + "|uri=" + esc(uri.toString())
                + "|count=" + count + "|rows=" + rows
                + "|first=" + esc(first) + "|res=" + (ok ? "OK" : "FAIL")
                + "|self=" + (ok ? "none" : selfError(err))
                + "|ex=" + err);
    }

    private void bundleQuery(String tag, Uri uri, String[] proj, Bundle args) {
        qTotal++;
        int count = -1;
        int rows = 0;
        String first = "none";
        String err = "none";
        boolean ok = false;
        Cursor c = null;
        try {
            c = cr.query(uri, proj, args, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                ok = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
                if (c.moveToFirst()) {
                    rows = 1;
                    first = "id=" + colString(c, "_id")
                            + ",data=" + colString(c, "_data")
                            + ",rel=" + colString(c, "relative_path");
                    while (rows < MAX_SCAN && c.moveToNext()) {
                        rows++;
                    }
                }
            }
        } catch (Throwable t) {
            err = fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            qOk++;
            qRows += rows;
        }
        line("TEST|C|bundle|" + tag + "|uri=" + esc(uri.toString())
                + "|count=" + count + "|rows=" + rows
                + "|first=" + esc(first) + "|res=" + (ok ? "OK" : "FAIL")
                + "|self=" + (ok ? "none" : selfError(err))
                + "|ex=" + err);
    }

    // ------------------------------------------------------------------ D
    private void testD() {
        line("TEST|D|begin");
        List<Pick> picks = pickTargets();
        line("TEST|D|picks|n=" + picks.size());
        List<Base> bases = new ArrayList<Base>();
        bases.add(new Base("files-primary",
                MediaStore.Files.getContentUri("external_primary")));
        bases.add(new Base("files-external",
                MediaStore.Files.getContentUri("external")));
        bases.add(new Base("images-primary",
                MediaStore.Images.Media.getContentUri("external_primary")));
        bases.add(new Base("images-external",
                MediaStore.Images.Media.getContentUri("external")));

        for (Pick p : picks) {
            for (Base b : bases) {
                Uri uri = ContentUris.withAppendedId(b.uri, p.id);
                openInputStream(p, b, uri);
                openPfd(p, b, uri);
                openAsset(p, b, uri);
                openTyped(p, b, uri);
                loadThumb(p, b, uri);
                requireOriginal(p, b, uri);
            }
        }

        for (Pick p : picks) {
            directTests(p);
        }
        line("TEST|D|end");
    }

    private List<Pick> pickTargets() {
        Uri filesPrimary = MediaStore.Files.getContentUri("external_primary");
        String source = "dcim";
        List<Pick> images = new ArrayList<Pick>();
        List<Pick> others = new ArrayList<Pick>();

        int scanned = collectPicks(filesPrimary,
                "(relative_path LIKE 'DCIM%' OR _data LIKE '/storage/emulated/0/DCIM/%')",
                images, others);
        if (scanned <= 0) {
            images.clear();
            others.clear();
            scanned = collectPicks(filesPrimary, "relative_path LIKE 'DCIM%'",
                    images, others, "dcim-simple");
        }
        if (images.isEmpty() && others.isEmpty()) {
            source = "fallback-any";
            scanned = collectPicks(filesPrimary, null, images, others, "fallback-any");
        }
        line("TEST|D|pick|source=" + source + "|scanned=" + scanned
                + "|images=" + images.size() + "|others=" + others.size());

        List<Pick> out = new ArrayList<Pick>();
        for (Pick p : images) {
            if (out.size() >= 3) {
                break;
            }
            out.add(p);
        }
        for (Pick p : others) {
            if (out.size() >= 3) {
                break;
            }
            out.add(p);
        }
        for (Pick p : out) {
            line("TEST|D|pick|id=" + p.id + "|media_type=" + p.mediaType
                    + "|data=" + esc(p.data)
                    + "|rel=" + esc(p.rel)
                    + "|display=" + esc(p.display));
        }
        return out;
    }

    private int collectPicks(Uri uri, String sel, List<Pick> images, List<Pick> others) {
        return collectPicks(uri, sel, images, others, "dcim");
    }

    private int collectPicks(Uri uri, String sel, List<Pick> images,
                             List<Pick> others, String tag) {
        int scanned = 0;
        Cursor c = null;
        try {
            c = cr.query(uri, PICK_COLS, sel, null, "_id DESC");
            if (c == null) {
                line("TEST|D|pick|source=" + tag + "|res=NULL");
                return -1;
            }
            while (scanned < MAX_SCAN && c.moveToNext()) {
                scanned++;
                Pick p = new Pick();
                p.id = c.getLong(0);
                p.data = colString(c, "_data");
                p.mediaType = colInt(c, "media_type", -1);
                p.rel = colString(c, "relative_path");
                p.display = colString(c, "_display_name");
                if (p.mediaType == 1) {
                    images.add(p);
                } else {
                    others.add(p);
                }
            }
        } catch (Throwable t) {
            line("TEST|D|pick|source=" + tag + "|res=ERR|ex=" + fmt(t));
            return -2;
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        return scanned;
    }

    private void openInputStream(Pick p, Base b, Uri uri) {
        openTotal++;
        StringBuilder sb = new StringBuilder(openPrefix(p, b, "openInputStream", uri));
        boolean ok = false;
        InputStream is = null;
        try {
            is = cr.openInputStream(uri);
            if (is == null) {
                sb.append("|res=NULL");
            } else {
                boolean[] capped = new boolean[1];
                long bytes = readStream(is, capped);
                ok = true;
                sb.append("|res=OK|bytes=").append(bytes);
                if (capped[0]) {
                    sb.append("|capped=1");
                }
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (is != null) {
                try {
                    is.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            openOk++;
        }
        line(sb.toString());
    }

    private void openPfd(Pick p, Base b, Uri uri) {
        openTotal++;
        StringBuilder sb = new StringBuilder(openPrefix(p, b, "openFileDescriptor-r", uri));
        boolean ok = false;
        ParcelFileDescriptor pfd = null;
        try {
            pfd = cr.openFileDescriptor(uri, "r");
            if (pfd == null) {
                sb.append("|res=NULL");
            } else {
                ok = true;
                int fd = pfd.getFd();
                String link = readlink(fd);
                long size;
                try {
                    size = pfd.getStatSize();
                } catch (Throwable t) {
                    size = Long.MIN_VALUE;
                    sb.append("|statSizeErr=").append(fmt(t));
                }
                sb.append("|res=OK|fd=").append(fd)
                        .append("|link=").append(esc(link))
                        .append("|size=").append(size);
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (pfd != null) {
                try {
                    pfd.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            openOk++;
        }
        line(sb.toString());
    }

    private void openAsset(Pick p, Base b, Uri uri) {
        openTotal++;
        StringBuilder sb = new StringBuilder(openPrefix(p, b, "openAssetFileDescriptor-r", uri));
        boolean ok = false;
        android.content.res.AssetFileDescriptor afd = null;
        try {
            afd = cr.openAssetFileDescriptor(uri, "r");
            if (afd == null) {
                sb.append("|res=NULL");
            } else {
                ok = true;
                ParcelFileDescriptor pfd = afd.getParcelFileDescriptor();
                int fd = pfd == null ? -1 : pfd.getFd();
                String link = readlink(fd);
                sb.append("|res=OK|fd=").append(fd)
                        .append("|link=").append(esc(link))
                        .append("|length=").append(afd.getLength())
                        .append("|start=").append(afd.getStartOffset());
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (afd != null) {
                try {
                    afd.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            openOk++;
        }
        line(sb.toString());
    }

    private void openTyped(Pick p, Base b, Uri uri) {
        openTotal++;
        StringBuilder sb = new StringBuilder(openPrefix(p, b, "openTypedAsset-image", uri));
        boolean ok = false;
        android.content.res.AssetFileDescriptor afd = null;
        try {
            afd = cr.openTypedAssetFileDescriptor(uri, "image/*", null);
            if (afd == null) {
                sb.append("|res=NULL");
            } else {
                ok = true;
                ParcelFileDescriptor pfd = afd.getParcelFileDescriptor();
                int fd = pfd == null ? -1 : pfd.getFd();
                String link = readlink(fd);
                sb.append("|res=OK|fd=").append(fd)
                        .append("|link=").append(esc(link))
                        .append("|length=").append(afd.getLength())
                        .append("|start=").append(afd.getStartOffset());
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (afd != null) {
                try {
                    afd.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            openOk++;
        }
        line(sb.toString());
    }

    private void loadThumb(Pick p, Base b, Uri uri) {
        thumbTotal++;
        StringBuilder sb = new StringBuilder(openPrefix(p, b, "loadThumbnail-360", uri));
        boolean ok = false;
        Bitmap bmp = null;
        try {
            bmp = cr.loadThumbnail(uri, THUMB_SIZE, null);
            if (bmp == null) {
                sb.append("|res=NULL");
            } else {
                ok = true;
                sb.append("|res=OK|w=").append(bmp.getWidth())
                        .append("|h=").append(bmp.getHeight())
                        .append("|bytes=").append(bmp.getByteCount())
                        .append("|config=").append(bmp.getConfig());
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (bmp != null) {
                bmp.recycle();
            }
        }
        if (ok) {
            thumbOk++;
        }
        line(sb.toString());
    }

    private void requireOriginal(Pick p, Base b, Uri uri) {
        openTotal++;
        StringBuilder sb = new StringBuilder(openPrefix(p, b, "setRequireOriginal+openInputStream", uri));
        boolean ok = false;
        InputStream is = null;
        try {
            Uri orig = MediaStore.setRequireOriginal(uri);
            sb.append("|orig=").append(esc(orig.toString()));
            is = cr.openInputStream(orig);
            if (is == null) {
                sb.append("|res=NULL");
            } else {
                boolean[] capped = new boolean[1];
                long bytes = readStream(is, capped);
                ok = true;
                sb.append("|res=OK|bytes=").append(bytes);
                if (capped[0]) {
                    sb.append("|capped=1");
                }
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (is != null) {
                try {
                    is.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            openOk++;
        }
        line(sb.toString());
    }

    private static String openPrefix(Pick p, Base b, String op, Uri uri) {
        return "TEST|D|op|id=" + p.id + "|base=" + b.tag + "|op=" + op
                + "|uri=" + esc(uri.toString());
    }

    private void directTests(Pick p) {
        String prefix = classifyData(p.data);
        line("TEST|D|direct|id=" + p.id + "|data=" + esc(p.data)
                + "|prefix=" + prefix + "|mnt_user=" + (p.data != null && p.data.startsWith("/mnt/user")));
        if (p.data == null) {
            line("TEST|D|direct|id=" + p.id + "|kind=all|res=SKIP|reason=_data-null");
            return;
        }
        directFileInput(p, p.data);
        directOsOpen(p, p.data);
        directOsStat(p, p.data);
    }

    private void directFileInput(Pick p, String data) {
        directTotal++;
        StringBuilder sb = new StringBuilder("TEST|D|direct|id=").append(p.id)
                .append("|kind=fileinput|path=").append(esc(data));
        boolean ok = false;
        FileInputStream fis = null;
        try {
            fis = new FileInputStream(data);
            int fd = -1;
            String link = "na";
            try {
                ParcelFileDescriptor pfd = ParcelFileDescriptor.dup(fis.getFD());
                if (pfd != null) {
                    fd = pfd.getFd();
                    link = readlink(fd);
                    pfd.close();
                }
            } catch (Throwable t) {
                sb.append("|fdErr=").append(fmt(t));
            }
            boolean[] capped = new boolean[1];
            long bytes = readStream(fis, capped);
            ok = true;
            File f = new File(data);
            sb.append("|res=OK|bytes=").append(bytes);
            if (capped[0]) {
                sb.append("|capped=1");
            }
            sb.append("|fd=").append(fd)
                    .append("|link=").append(esc(link))
                    .append("|size=").append(safeLength(f))
                    .append("|canRead=").append(safeCanRead(f));
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (fis != null) {
                try {
                    fis.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            directOk++;
        }
        line(sb.toString());
    }

    private void directOsOpen(Pick p, String data) {
        directTotal++;
        StringBuilder sb = new StringBuilder("TEST|D|direct|id=").append(p.id)
                .append("|kind=os-open|path=").append(esc(data));
        boolean ok = false;
        FileDescriptor fdObj = null;
        try {
            fdObj = Os.open(data, OsConstants.O_RDONLY, 0);
            int fd = fdInt(fdObj);
            String link = readlink(fd);
            byte[] buf = new byte[64];
            int n;
            try {
                n = Os.read(fdObj, buf, 0, buf.length);
            } catch (Throwable t) {
                n = -1;
                sb.append("|readErr=").append(fmt(t));
            }
            StructStat st = null;
            try {
                st = Os.fstat(fdObj);
            } catch (Throwable t) {
                sb.append("|fstatErr=").append(fmt(t));
            }
            ok = true;
            sb.append("|res=OK|fd=").append(fd)
                    .append("|link=").append(esc(link))
                    .append("|readBytes=").append(n);
            if (st != null) {
                sb.append("|dev=").append(st.st_dev)
                        .append("|ino=").append(st.st_ino)
                        .append("|uid=").append(st.st_uid)
                        .append("|mode=0").append(Integer.toOctalString(st.st_mode & 07777))
                        .append("|size=").append(st.st_size);
            }
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        } finally {
            if (fdObj != null) {
                try {
                    Os.close(fdObj);
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            directOk++;
        }
        line(sb.toString());
    }

    private void directOsStat(Pick p, String data) {
        directTotal++;
        StringBuilder sb = new StringBuilder("TEST|D|direct|id=").append(p.id)
                .append("|kind=os-stat|path=").append(esc(data));
        boolean ok = false;
        try {
            StructStat st = Os.stat(data);
            ok = true;
            sb.append("|res=OK")
                    .append("|dev=").append(st.st_dev)
                    .append("|ino=").append(st.st_ino)
                    .append("|uid=").append(st.st_uid)
                    .append("|gid=").append(st.st_gid)
                    .append("|mode=0").append(Integer.toOctalString(st.st_mode & 07777))
                    .append("|size=").append(st.st_size)
                    .append("|nlink=").append(st.st_nlink);
        } catch (Throwable t) {
            sb.append("|res=ERR|ex=").append(fmt(t));
        }
        if (ok) {
            directOk++;
        }
        line(sb.toString());
    }

    // ------------------------------------------------------------------ E
    private void testE() {
        line("TEST|E|begin");
        String name = "fullprobe-hello-" + ts + ".txt";
        Uri collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
        Uri uri = null;
        boolean insertException = false;
        try {
            ContentValues v = new ContentValues();
            v.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
            v.put(MediaStore.MediaColumns.MIME_TYPE, "text/plain");
            v.put(MediaStore.MediaColumns.RELATIVE_PATH, "Download/");
            v.put(MediaStore.MediaColumns.IS_PENDING, 1);
            uri = cr.insert(collection, v);
            line("TEST|E|write|phase=insert|name=" + name
                    + "|collection=" + esc(collection.toString())
                    + "|res=" + (uri == null ? "NULL" : "OK")
                    + "|uri=" + esc(String.valueOf(uri)));
        } catch (Throwable t) {
            insertException = true;
            line("TEST|E|write|phase=insert|name=" + name
                    + "|res=ERR|ex=" + fmt(t));
        }

        int bytes = -1;
        if (uri != null) {
            OutputStream os = null;
            try {
                os = cr.openOutputStream(uri);
                if (os == null) {
                    line("TEST|E|write|phase=openOutputStream|res=NULL");
                } else {
                    byte[] body = "Hello World".getBytes(StandardCharsets.UTF_8);
                    os.write(body);
                    os.flush();
                    bytes = body.length;
                    line("TEST|E|write|phase=openOutputStream|res=OK|bytes=" + bytes);
                }
            } catch (Throwable t) {
                line("TEST|E|write|phase=openOutputStream|res=ERR|ex=" + fmt(t));
            } finally {
                if (os != null) {
                    try {
                        os.close();
                    } catch (Throwable ignored) {
                    }
                }
            }

            try (Cursor c = cr.query(uri,
                    new String[]{"_data", "relative_path", "is_pending",
                            "_display_name", "volume_name"},
                    null, null, null)) {
                if (c != null && c.moveToFirst()) {
                    line("TEST|E|write|phase=query|_data=" + esc(colString(c, "_data"))
                            + "|relative_path=" + esc(colString(c, "relative_path"))
                            + "|is_pending=" + esc(colString(c, "is_pending"))
                            + "|display_name=" + esc(colString(c, "_display_name"))
                            + "|volume_name=" + esc(colString(c, "volume_name")));
                } else {
                    line("TEST|E|write|phase=query|res=EMPTY");
                }
            } catch (Throwable t) {
                line("TEST|E|write|phase=query|res=ERR|ex=" + fmt(t));
            }

            try {
                ContentValues done = new ContentValues();
                done.put(MediaStore.MediaColumns.IS_PENDING, 0);
                int updated = cr.update(uri, done, null, null);
                line("TEST|E|write|phase=updatePending|res=OK|rows=" + updated);
            } catch (Throwable t) {
                line("TEST|E|write|phase=updatePending|res=ERR|ex=" + fmt(t));
            }

            try {
                int deleted = cr.delete(uri, null, null);
                line("TEST|E|write|phase=delete|res=OK|rows=" + deleted);
            } catch (Throwable t) {
                line("TEST|E|write|phase=delete|res=ERR|ex=" + fmt(t));
            }
        }

        if (insertException) {
            writeResult = "FAIL";
        } else if (uri == null) {
            writeResult = "NULL";
        } else if (bytes == 11) {
            writeResult = "OK";
        } else {
            writeResult = "FAIL";
        }
        line("TEST|E|write|final|res=" + writeResult + "|bytes=" + bytes
                + "|name=" + name);
        line("TEST|E|end");
    }

    // ------------------------------------------------------------------ G
    // 分身/存储根/目录扫描/MediaStore 矩阵/选择条件/files 模型/open/provider。
    // 每条 TEST|G| 行独立 try/catch；失败写 res=FAIL|ex= 不中断整份报告。
    private static final String[] G_DIRS = {
            "DCIM", "DCIM/Camera", "Pictures", "Download",
            "Documents", "Movies", "Music"
    };
    private static final String[] G_MS_COLS = {
            "_id", "_data", "relative_path", "_display_name", "mime_type",
            "_size", "bucket_id", "bucket_display_name", "owner_package_name",
            "volume_name", "is_pending", "is_trashed", "date_added", "datetaken"
    };
    // 兼容降级：真实 ROM 若拒绝 datetaken 等列，逐级退回更小的投影；
    // 正常路径不应触发（触发会写 RETRY 行，便于发现 ROM 差异）。
    private static final String[] G_MS_COLS_SAFE = {
            "_id", "_data", "relative_path", "_display_name", "mime_type",
            "_size", "bucket_id", "bucket_display_name", "owner_package_name",
            "volume_name", "is_pending", "is_trashed", "date_added"
    };
    private static final String[] G_MS_COLS_MIN = {
            "_id", "_data", "relative_path"
    };

    private void testG() {
        line("TEST|G|begin");
        try {
            gUser = uid / 100000;
            gClone = gUser != 0;
            line("TEST|G|identity|uid=" + uid + "|user_id=" + gUser
                    + "|is_clone=" + gClone + "|pkg=" + esc(pkg)
                    + "|pid=" + Process.myPid() + "|proc=" + esc(readProcName()));
        } catch (Throwable t) {
            line("TEST|G|identity|res=FAIL|ex=" + fmt(t));
        }
        testGRoots();
        testGDirs();
        testGMatrix();
        testGSelections();
        testGFilesModel();
        testGOpen();
        testGProvider();
        line("TEST|G|summary|dcim_files=" + gDcimFiles
                + "|pictures_files=" + gPicturesFiles
                + "|media_rows=" + gMediaRows
                + "|media_open_ok=" + gOpenOk + "/3"
                + "|media_open_attempts=" + gOpenAttempts
                + "|first_image=" + esc(gFirstImagePath));
        line("TEST|G|end");
    }

    private void testGRoots() {
        try {
            List<String[]> roots = new ArrayList<String[]>();
            roots.add(new String[]{"emulated-0", "/storage/emulated/0"});
            roots.add(new String[]{"emulated-user", "/storage/emulated/" + gUser});
            String envPath = null;
            try {
                File env = Environment.getExternalStorageDirectory();
                if (env != null) {
                    envPath = env.getAbsolutePath();
                }
            } catch (Throwable t) {
                line("TEST|G|root|tag=env-ext|res=FAIL|ex=" + fmt(t));
            }
            if (envPath != null) {
                roots.add(new String[]{"env-ext", envPath});
            }
            for (String[] r : roots) {
                try {
                    File f = new File(r[1]);
                    line("TEST|G|root|tag=" + r[0] + "|path=" + esc(r[1])
                            + fileFacts(f));
                } catch (Throwable t) {
                    line("TEST|G|root|tag=" + r[0] + "|res=FAIL|ex=" + fmt(t));
                }
            }
        } catch (Throwable t) {
            line("TEST|G|roots|res=FAIL|ex=" + fmt(t));
        }
    }

    private void testGDirs() {
        try {
            scanGTree("emulated-0", "/storage/emulated/0");
            scanGTree("emulated-user", "/storage/emulated/" + gUser);
        } catch (Throwable t) {
            line("TEST|G|dirs|res=FAIL|ex=" + fmt(t));
        }
    }

    private void scanGTree(String rootTag, String rootPath) {
        for (String rel : G_DIRS) {
            try {
                scanGDir(rootTag, rootPath, rel);
            } catch (Throwable t) {
                line("TEST|G|dir|root=" + rootTag + "|rel=" + rel
                        + "|res=FAIL|ex=" + fmt(t));
            }
        }
    }

    private void scanGDir(String rootTag, String rootPath, String rel) {
        String path = rootPath + "/" + rel;
        File dir = new File(path);
        Boolean exists = null;
        Boolean canRead = null;
        int total = -1;
        int images = -1;
        String names = "none";
        try {
            exists = Boolean.valueOf(dir.exists());
            canRead = Boolean.valueOf(dir.canRead());
            if (exists.booleanValue() && dir.isDirectory()) {
                File[] fs = dir.listFiles();
                if (fs == null) {
                    names = "null-listFiles";
                } else {
                    total = fs.length;
                    int img = 0;
                    int listed = 0;
                    StringBuilder sb = new StringBuilder();
                    for (File f : fs) {
                        if (f == null) {
                            continue;
                        }
                        String n = f.getName();
                        if (isImageName(n)) {
                            img++;
                            if (gFirstImagePath == null && f.isFile()) {
                                gFirstImagePath = f.getAbsolutePath();
                            }
                        }
                        if (listed < 5) {
                            listed++;
                            if (sb.length() > 0) {
                                sb.append(',');
                            }
                            sb.append(trunc(n, 60));
                        }
                    }
                    images = img;
                    names = sb.length() == 0 ? "empty" : sb.toString();
                }
            }
        } catch (Throwable t) {
            line("TEST|G|dir|root=" + rootTag + "|rel=" + rel + "|res=FAIL|ex=" + fmt(t));
            return;
        }
        line("TEST|G|dir|root=" + rootTag + "|rel=" + rel + "|path=" + esc(path)
                + "|exists=" + exists + "|canRead=" + canRead
                + "|total=" + total + "|images=" + images
                + "|names=" + esc(names));
        // CLONE 汇总用 app 自身用户根（user0 → /storage/emulated/0，clone → /storage/emulated/999）。
        if (rootPath.equals("/storage/emulated/" + gUser)) {
            if ("DCIM".equals(rel)) {
                gDcimFiles = images;
            } else if ("Pictures".equals(rel)) {
                gPicturesFiles = images;
            }
        }
    }

    private static boolean isImageName(String n) {
        if (n == null) {
            return false;
        }
        String l = n.toLowerCase(Locale.US);
        return l.endsWith(".jpg") || l.endsWith(".jpeg") || l.endsWith(".png")
                || l.endsWith(".gif") || l.endsWith(".webp") || l.endsWith(".heic");
    }

    private void testGMatrix() {
        Uri primary = Uri.parse("content://media/external_primary/images/media");
        Uri external = Uri.parse("content://media/external/images/media");
        try {
            // 探针自检：G 段全投影列名是否被当前 MediaProvider 接受（区分探针自身错误）。
            probeGCols("external_primary/images/media", primary);
            probeGCols("external/images/media", external);
            queryGCount("external_primary/images/media", primary, "null");
            gMediaRows = queryGFull("external_primary/images/media", primary, true);
            queryGCount("external/images/media", external, "null");
            queryGFull("external/images/media", external, false);
        } catch (Throwable t) {
            line("TEST|G|matrix|res=FAIL|ex=" + fmt(t));
        }
    }

    private void probeGCols(String tag, Uri uri) {
        int count = -1;
        boolean ok = false;
        String err = "none";
        Cursor c = null;
        try {
            c = cr.query(uri, G_MS_COLS, null, null, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                ok = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
            }
        } catch (Throwable t) {
            err = fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|G|selfcheck|uri=" + tag + "|proj=full|count=" + count
                + "|res=" + (ok ? "OK" : "FAIL") + "|self=" + (ok ? "none" : selfError(err))
                + "|ex=" + err);
    }

    private void queryGCount(String tag, Uri uri, String projTag) {
        int count = -1;
        boolean ok = false;
        String err = "none";
        Cursor c = null;
        try {
            c = cr.query(uri, null, null, null, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                ok = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
            }
        } catch (Throwable t) {
            err = "query:" + fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|G|ms|uri=" + tag + "|proj=" + projTag + "|count=" + count
                + "|res=" + (ok ? "OK" : "FAIL") + "|ex=" + err);
    }

    private int queryGFull(String tag, Uri uri, boolean collectIds) {
        String[][] attempts = {
                {"full", "none", "FULL"},
                {"safe", "datetaken", "SAFE"},
                {"min", "datetaken,mime,bucket,owner_pkg,volume,pending,trashed,date_added", "MIN"}
        };
        String projTag = "full";
        String dropped = "none";
        int count = -1;
        int rows = 0;
        String err = "none";
        String queryErr = "none";
        boolean ok = false;
        Cursor c = null;
        TreeMap<String, Integer> buckets = new TreeMap<String, Integer>();
        for (int a = 0; a < attempts.length; a++) {
            projTag = attempts[a][0];
            dropped = attempts[a][1];
            count = -1;
            rows = 0;
            ok = false;
            err = "none";
            c = null;
            buckets.clear();
            try {
                c = cr.query(uri, projectionFor(attempts[a][2]), null, null, null);
                if (c == null) {
                    err = "cursor=null";
                } else {
                    ok = true;
                    try {
                        count = c.getCount();
                    } catch (Throwable t) {
                        err = "getCount:" + fmt(t);
                    }
                    while (rows < MAX_SCAN && c.moveToNext()) {
                        rows++;
                        long id = -1;
                        try {
                            id = c.getLong(c.getColumnIndex("_id"));
                        } catch (Throwable ignored) {
                        }
                        String data = colString(c, "_data");
                        String rel = colString(c, "relative_path");
                        String bucket = colString(c, "bucket_display_name");
                        String ownerPkg = colString(c, "owner_package_name");
                        String mime = colString(c, "mime_type");
                        long size = -1;
                        try {
                            int si = c.getColumnIndex("_size");
                            if (si >= 0 && !c.isNull(si)) {
                                size = c.getLong(si);
                            }
                        } catch (Throwable ignored) {
                        }
                        if (collectIds && gPrimaryIds.size() < 3) {
                            gPrimaryIds.add(Long.valueOf(id));
                        }
                        if (rows <= 10) {
                            line("TEST|G|row|uri=" + tag + "|id=" + id
                                    + "|_data=" + esc(trunc(data, 220))
                                    + "|rel=" + esc(trunc(rel, 120))
                                    + "|bucket=" + esc(trunc(bucket, 80))
                                    + "|owner_pkg=" + esc(trunc(ownerPkg, 120))
                                    + "|mime=" + esc(trunc(mime, 80))
                                    + "|size=" + size);
                        }
                        if (bucket != null) {
                            Integer n = buckets.get(bucket);
                            buckets.put(bucket, n == null ? 1 : n + 1);
                        }
                    }
                }
            } catch (Throwable t) {
                queryErr = fmt(t);
                err = "query:" + queryErr;
                ok = false;
            } finally {
                if (c != null) {
                    try {
                        c.close();
                    } catch (Throwable ignored) {
                    }
                }
            }
            if (ok) {
                break;
            }
            if (a == attempts.length - 1) {
                break;
            }
            line("TEST|G|ms|uri=" + tag + "|proj=" + projTag
                    + "|res=RETRY|dropped=" + dropped + "|ex=" + trunc(queryErr, 300));
        }
        line("TEST|G|ms|uri=" + tag + "|proj=" + projTag + "|count=" + count
                + "|rows=" + rows + "|dropped=" + dropped
                + "|res=" + (ok ? "OK" : "FAIL") + "|ex=" + err);
        line("TEST|G|buckets|uri=" + tag + "|top=" + esc(topBuckets(buckets, 20)));
        return rows;
    }

    private static String[] projectionFor(String tag) {
        if ("SAFE".equals(tag)) {
            return G_MS_COLS_SAFE;
        }
        if ("MIN".equals(tag)) {
            return G_MS_COLS_MIN;
        }
        return G_MS_COLS;
    }

    private static String topBuckets(TreeMap<String, Integer> map, int max) {
        List<String> keys = new ArrayList<String>(map.keySet());
        // 按计数降序（同计数按名字升序）；数据量很小，直接冒泡选择。
        for (int i = 0; i < keys.size(); i++) {
            int best = i;
            for (int j = i + 1; j < keys.size(); j++) {
                int cb = map.get(keys.get(best)).intValue();
                int cj = map.get(keys.get(j)).intValue();
                if (cj > cb || (cj == cb && keys.get(j).compareTo(keys.get(best)) < 0)) {
                    best = j;
                }
            }
            if (best != i) {
                String tmp = keys.get(i);
                keys.set(i, keys.get(best));
                keys.set(best, tmp);
            }
        }
        StringBuilder sb = new StringBuilder();
        int n = Math.min(max, keys.size());
        for (int i = 0; i < n; i++) {
            if (sb.length() > 0) {
                sb.append(',');
            }
            String k = keys.get(i);
            sb.append(trunc(k, 60)).append(':').append(map.get(k).intValue());
        }
        return sb.length() == 0 ? "none" : sb.toString();
    }

    private void testGSelections() {
        Uri primary = Uri.parse("content://media/external_primary/images/media");
        selG("data-dcim-0", primary,
                "_data LIKE '/storage/emulated/0/DCIM%'");
        selG("data-dcim-user", primary,
                "_data LIKE '/storage/emulated/" + gUser + "/DCIM%'");
        selG("rel-dcim", primary, "relative_path LIKE 'DCIM/%'");
        selG("rel-pictures", primary, "relative_path LIKE 'Pictures/%'");
    }

    private void selG(String tag, Uri uri, String sel) {
        int count = -1;
        boolean ok = false;
        String err = "none";
        Cursor c = null;
        try {
            c = cr.query(uri, new String[]{"_id"}, sel, null, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                ok = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
            }
        } catch (Throwable t) {
            err = "query:" + fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|G|sel|tag=" + tag + "|sel=" + esc(sel) + "|count=" + count
                + "|res=" + (ok ? "OK" : "FAIL") + "|ex=" + err);
    }

    private void testGFilesModel() {
        Uri filePrimary = Uri.parse("content://media/external_primary/file");
        Uri fileExternal = Uri.parse("content://media/external/file");
        filesG("file-primary", filePrimary, null, "null");
        filesG("file-primary", filePrimary, "media_type=1", "image");
        filesG("file-external", fileExternal, null, "null");
        filesG("file-external", fileExternal, "media_type=1", "image");
    }

    private void filesG(String uriTag, Uri uri, String sel, String selTag) {
        int count = -1;
        boolean ok = false;
        String err = "none";
        Cursor c = null;
        try {
            c = cr.query(uri, new String[]{"_id"}, sel, null, null);
            if (c == null) {
                err = "cursor=null";
            } else {
                ok = true;
                try {
                    count = c.getCount();
                } catch (Throwable t) {
                    err = "getCount:" + fmt(t);
                }
            }
        } catch (Throwable t) {
            err = "query:" + fmt(t);
        } finally {
            if (c != null) {
                try {
                    c.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|G|files|uri=" + uriTag + "|sel=" + selTag + "|count=" + count
                + "|res=" + (ok ? "OK" : "FAIL") + "|ex=" + err);
    }

    private void testGOpen() {
        try {
            Uri primary = Uri.parse("content://media/external_primary/images/media");
            int n = Math.min(3, gPrimaryIds.size());
            for (int i = 0; i < n; i++) {
                gOpenAttempts++;
                long id = gPrimaryIds.get(i).longValue();
                Uri u = ContentUris.withAppendedId(primary, id);
                openG(i, id, u);
            }
            if (n == 0) {
                line("TEST|G|open|res=SKIP|reason=no-media-rows");
            }
            if (gFirstImagePath != null) {
                fileG(gFirstImagePath);
            } else {
                line("TEST|G|fileopen|res=SKIP|reason=no-image-file");
            }
        } catch (Throwable t) {
            line("TEST|G|open|res=FAIL|ex=" + fmt(t));
        }
    }

    private void openG(int idx, long id, Uri u) {
        ParcelFileDescriptor pfd = null;
        android.content.res.AssetFileDescriptor afd = null;
        InputStream in = null;
        boolean ok = false;
        int fd = -1;
        long len = -1;
        String read = "fail";
        String hex = "";
        String err = "none";
        try {
            pfd = cr.openFileDescriptor(u, "r");
            if (pfd == null) {
                err = "pfd=null";
            } else {
                fd = pfd.getFd();
                try {
                    afd = cr.openAssetFileDescriptor(u, "r");
                    if (afd != null) {
                        len = afd.getLength();
                        in = afd.createInputStream();
                    }
                } catch (Throwable t) {
                    err = "afd:" + fmt(t);
                }
                if (in == null) {
                    in = new FileInputStream(pfd.getFileDescriptor());
                }
                byte[] buf = new byte[16];
                int r = in.read(buf, 0, 16);
                if (r > 0) {
                    read = "ok";
                    hex = hexOf(buf, r);
                } else if (r == 0) {
                    read = "eof";
                }
                ok = true;
            }
        } catch (Throwable t) {
            err = fmt(t);
        } finally {
            if (in != null) {
                try {
                    in.close();
                } catch (Throwable ignored) {
                }
            }
            if (afd != null) {
                try {
                    afd.close();
                } catch (Throwable ignored) {
                }
            }
            if (pfd != null) {
                try {
                    pfd.close();
                } catch (Throwable ignored) {
                }
            }
        }
        if (ok) {
            gOpenOk++;
        }
        line("TEST|G|open|idx=" + idx + "|id=" + id + "|uri=" + esc(u.toString())
                + "|res=" + (ok ? "OK" : "FAIL") + "|fd=" + fd + "|len=" + len
                + "|read16=" + read + "|hex=" + hex + "|ex=" + err);
    }

    private void fileG(String path) {
        FileInputStream in = null;
        boolean ok = false;
        String read = "fail";
        String hex = "";
        String err = "none";
        try {
            in = new FileInputStream(path);
            byte[] buf = new byte[16];
            int r = in.read(buf, 0, 16);
            if (r > 0) {
                read = "ok";
                hex = hexOf(buf, r);
            } else if (r == 0) {
                read = "eof";
            }
            ok = true;
        } catch (Throwable t) {
            err = fmt(t);
        } finally {
            if (in != null) {
                try {
                    in.close();
                } catch (Throwable ignored) {
                }
            }
        }
        line("TEST|G|fileopen|path=" + esc(path) + "|res=" + (ok ? "OK" : "FAIL")
                + "|read16=" + read + "|hex=" + hex + "|ex=" + err);
    }

    private static String hexOf(byte[] b, int n) {
        StringBuilder sb = new StringBuilder(n * 2);
        for (int i = 0; i < n; i++) {
            int v = b[i] & 0xff;
            if (v < 16) {
                sb.append('0');
            }
            sb.append(Integer.toHexString(v));
        }
        return sb.toString();
    }

    private void testGProvider() {
        try {
            String resolved = "none";
            boolean client = false;
            String err = "none";
            try {
                ProviderInfo pi = ctx.getPackageManager().resolveContentProvider("media", 0);
                if (pi != null) {
                    resolved = pi.packageName;
                }
            } catch (Throwable t) {
                err = "resolve:" + fmt(t);
            }
            ContentProviderClient cpc = null;
            try {
                cpc = cr.acquireContentProviderClient("media");
                client = cpc != null;
            } catch (Throwable t) {
                err = "client:" + fmt(t);
            } finally {
                if (cpc != null) {
                    try {
                        cpc.close();
                    } catch (Throwable ignored) {
                    }
                }
            }
            line("TEST|G|provider|authority=media|resolved_pkg=" + esc(resolved)
                    + "|client=" + client + "|res=OK|ex=" + err);
        } catch (Throwable t) {
            line("TEST|G|provider|res=FAIL|ex=" + fmt(t));
        }
    }

    private static String readProcName() {
        InputStream in = null;
        try {
            in = new FileInputStream("/proc/self/cmdline");
            byte[] buf = new byte[512];
            int n = in.read(buf);
            if (n <= 0) {
                return "unknown";
            }
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < n; i++) {
                if (buf[i] == 0) {
                    break;
                }
                sb.append((char) buf[i]);
            }
            return trunc(sb.toString(), 200);
        } catch (Throwable t) {
            return "ERR:" + t.getClass().getSimpleName();
        } finally {
            if (in != null) {
                try {
                    in.close();
                } catch (Throwable ignored) {
                }
            }
        }
    }

    // ------------------------------------------------------------------ utils
    private long readStream(InputStream is, boolean[] capped) throws java.io.IOException {
        byte[] buf = new byte[16384];
        long total = 0;
        int n;
        while ((n = is.read(buf)) != -1) {
            total += n;
            if (total >= READ_CAP) {
                capped[0] = true;
                break;
            }
        }
        return total;
    }

    private static int fdInt(FileDescriptor fd) throws java.io.IOException {
        ParcelFileDescriptor p = ParcelFileDescriptor.dup(fd);
        try {
            return p.getFd();
        } finally {
            try {
                p.close();
            } catch (Throwable ignored) {
            }
        }
    }

    private static String readlink(int fd) {
        if (fd < 0) {
            return "na";
        }
        try {
            return Os.readlink("/proc/self/fd/" + fd);
        } catch (Throwable t) {
            return "ERR:" + t.getClass().getSimpleName() + ":" + t.getMessage();
        }
    }

    private static String classifyData(String data) {
        if (data == null) {
            return "null";
        }
        if (data.startsWith("/storage/")) {
            return "storage";
        }
        if (data.startsWith("/mnt/")) {
            return "mnt";
        }
        if (data.startsWith("/data/media")) {
            return "data-media";
        }
        return "other";
    }

    private static String colString(Cursor c, String name) {
        try {
            int i = c.getColumnIndex(name);
            if (i < 0) {
                return null;
            }
            return c.isNull(i) ? null : c.getString(i);
        } catch (Throwable t) {
            return "<ERR:" + t.getClass().getSimpleName() + ">";
        }
    }

    private static int colInt(Cursor c, String name, int def) {
        try {
            int i = c.getColumnIndex(name);
            if (i < 0) {
                return def;
            }
            return c.isNull(i) ? def : c.getInt(i);
        } catch (Throwable t) {
            return def;
        }
    }

    private static String mapString(TreeMap<Integer, Integer> map) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<Integer, Integer> e : map.entrySet()) {
            if (sb.length() > 0) {
                sb.append(',');
            }
            sb.append(e.getKey()).append(':').append(e.getValue());
        }
        return sb.length() == 0 ? "none" : sb.toString();
    }

    private static boolean containsAny(String s, String[] keys) {
        for (String k : keys) {
            if (s.contains(k)) {
                return true;
            }
        }
        return false;
    }

    private static long safeLength(File f) {
        try {
            return f.length();
        } catch (Throwable t) {
            return Long.MIN_VALUE;
        }
    }

    private static String safeCanRead(File f) {
        try {
            return String.valueOf(f.canRead());
        } catch (Throwable t) {
            return simpleErr(t);
        }
    }

    private static String simpleErr(Throwable t) {
        return "ERR:" + t.getClass().getSimpleName() + ":" + trunc(t.getMessage(), 120);
    }

    private static String iso() {
        return new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ", Locale.US)
                .format(new Date());
    }

    static String trunc(String s, int max) {
        if (s == null) {
            return "null";
        }
        if (s.length() <= max) {
            return s;
        }
        return s.substring(0, max) + "...(" + s.length() + ")";
    }

    static String esc(String s) {
        if (s == null) {
            return "null";
        }
        StringBuilder b = new StringBuilder(Math.min(s.length() + 8, 4200));
        for (int i = 0; i < s.length(); i++) {
            char ch = s.charAt(i);
            if (ch == '\n') {
                b.append("\\n");
            } else if (ch == '\r') {
                b.append("\\r");
            } else if (ch == '\t') {
                b.append("\\t");
            } else if (ch == '|') {
                b.append('/');
            } else if (ch < 0x20) {
                b.append(' ');
            } else {
                b.append(ch);
            }
            if (b.length() > 4000) {
                b.append("...");
                break;
            }
        }
        return b.toString();
    }

    static String fmt(Throwable t) {
        if (t == null) {
            return "null";
        }
        StringBuilder sb = new StringBuilder();
        Throwable cur = t;
        int depth = 0;
        while (cur != null && depth < 4) {
            if (depth > 0) {
                sb.append(" <- ");
            }
            sb.append(cur.getClass().getName()).append(": ")
                    .append(cur.getMessage());
            cur = cur.getCause();
            depth++;
        }
        StackTraceElement[] st = t.getStackTrace();
        sb.append(" @ ");
        int frames = Math.min(10, st.length);
        for (int i = 0; i < frames; i++) {
            if (i > 0) {
                sb.append("; ");
            }
            sb.append(st[i].toString());
        }
        Throwable[] sup = t.getSuppressed();
        if (sup != null && sup.length > 0) {
            sb.append(" |sup=");
            for (int i = 0; i < Math.min(3, sup.length); i++) {
                sb.append(sup[i].getClass().getSimpleName()).append(':')
                        .append(sup[i].getMessage()).append(';');
            }
        }
        return trunc(esc(sb.toString()), 1600);
    }

    // ------------------------------------------------------------------ holders
    private static final class UriDef {
        final String tag;
        final Uri uri;
        final boolean image;   // true=Images 集合（无 media_type 列）

        UriDef(String tag, Uri uri, boolean image) {
            this.tag = tag;
            this.uri = uri;
            this.image = image;
        }
    }

    private static final class Proj {
        final String tag;
        final String[] cols;

        Proj(String tag, String[] cols) {
            this.tag = tag;
            this.cols = cols;
        }
    }

    private static final class Sel {
        final String tag;
        final String sel;

        Sel(String tag, String sel) {
            this.tag = tag;
            this.sel = sel;
        }
    }

    private static final class Base {
        final String tag;
        final Uri uri;

        Base(String tag, Uri uri) {
            this.tag = tag;
            this.uri = uri;
        }
    }

    private static final class Pick {
        long id;
        String data;
        int mediaType;
        String rel;
        String display;
    }
}

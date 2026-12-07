package dev.si.dcimgrid;

import android.content.Context;
import android.util.Log;

import java.io.BufferedWriter;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStreamWriter;
import java.nio.charset.StandardCharsets;

/**
 * Full-probe reporter: every line goes to logcat tag "DCIMGridFull" and to
 * fullprobe-<ts>.txt. The primary file is getExternalFilesDir(null); when that
 * is unavailable (or unwritable) it falls back to getFilesDir(). If the primary
 * is the external app dir, an internal mirror is also written so root can always
 * find the report even when the SI namespace hides /sdcard/Android/data.
 */
final class ProbeLog {
    static final String TAG = "DCIMGridFull";

    private final Object lock = new Object();
    private BufferedWriter primary;
    private BufferedWriter mirror;
    private String path = "logcat-only";
    private String mirrorPath;
    private String note;
    private int lines;

    ProbeLog(Context ctx, String ts) {
        String name = "fullprobe-" + ts + ".txt";
        File internal = null;
        try {
            File dir = ctx.getFilesDir();
            if (dir != null) internal = new File(dir, name);
        } catch (Throwable ignored) {
        }

        try {
            File dir = ctx.getExternalFilesDir(null);
            if (dir != null) {
                File f = new File(dir, name);
                primary = open(f);
                path = f.getAbsolutePath();
            } else {
                note = "getExternalFilesDir=null";
            }
        } catch (Throwable t) {
            note = "external:" + t.getClass().getSimpleName() + ":" + t.getMessage();
            primary = null;
        }

        if (primary == null && internal != null) {
            try {
                primary = open(internal);
                path = internal.getAbsolutePath();
                note = (note == null ? "" : note + "; ") + "fallback=internal";
            } catch (Throwable t) {
                note = (note == null ? "" : note + "; ")
                        + "internal:" + t.getClass().getSimpleName() + ":" + t.getMessage();
                primary = null;
                path = "logcat-only";
            }
        }

        if (primary != null && internal != null
                && !path.equals(internal.getAbsolutePath())) {
            try {
                File m = new File(ctx.getFilesDir(), "fullprobe-" + ts + ".mirror.txt");
                mirror = open(m);
                mirrorPath = m.getAbsolutePath();
            } catch (Throwable t) {
                note = (note == null ? "" : note + "; ")
                        + "mirror:" + t.getClass().getSimpleName() + ":" + t.getMessage();
            }
        }
    }

    private static BufferedWriter open(File f) throws IOException {
        File p = f.getParentFile();
        if (p != null && !p.exists()) {
            //noinspection ResultOfMethodCallIgnored
            p.mkdirs();
        }
        return new BufferedWriter(new OutputStreamWriter(
                new FileOutputStream(f, false), StandardCharsets.UTF_8));
    }

    String path() {
        return path;
    }

    String mirrorPath() {
        return mirrorPath;
    }

    String note() {
        return note;
    }

    int lines() {
        return lines;
    }

    void line(String s) {
        if (s == null) s = "null";
        s = s.replace('\r', ' ').replace('\n', ' ');
        Log.i(TAG, s);
        synchronized (lock) {
            lines++;
            if (primary != null) {
                try {
                    primary.write(s);
                    primary.newLine();
                    primary.flush();
                } catch (Throwable t) {
                    try {
                        primary.close();
                    } catch (Throwable ignored) {
                    }
                    primary = null;
                    note = (note == null ? "" : note + "; ")
                            + "write-primary:" + t.getClass().getSimpleName() + ":" + t.getMessage();
                    // Promote the internal mirror so the report survives.
                    if (mirror != null) {
                        primary = mirror;
                        path = mirrorPath;
                        mirror = null;
                        mirrorPath = null;
                        try {
                            primary.write(s);
                            primary.newLine();
                            primary.flush();
                        } catch (Throwable ignored) {
                        }
                    }
                }
            }
            if (mirror != null) {
                try {
                    mirror.write(s);
                    mirror.newLine();
                    mirror.flush();
                } catch (Throwable t) {
                    try {
                        mirror.close();
                    } catch (Throwable ignored) {
                    }
                    mirror = null;
                }
            }
        }
    }

    void close() {
        synchronized (lock) {
            if (primary != null) {
                try {
                    primary.flush();
                    primary.close();
                } catch (Throwable ignored) {
                }
                primary = null;
            }
            if (mirror != null) {
                try {
                    mirror.flush();
                    mirror.close();
                } catch (Throwable ignored) {
                }
                mirror = null;
            }
        }
    }
}

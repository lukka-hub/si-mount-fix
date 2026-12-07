package dev.si.dcimgrid;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.DialogInterface;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.MediaStore;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/**
 * Full-probe UI.
 *
 * The activity no longer needs a "read DCIM" tap: as soon as a usable media
 * permission is present (or the automatic permission request returns), the full
 * probe starts on a background thread. The only manual actions are "re-run full
 * probe" and the legacy "write Hello World" check.
 */
public class MainActivity extends Activity {
    static final String TAG = "DCIMGridFull";
    static final int REQ_PERMS = 1001;

    private final Handler ui = new Handler(Looper.getMainLooper());
    private TextView status;
    private Button rerun;
    private Button writeBtn;
    private volatile boolean running;
    private String lastFile = "";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(0xFFF5F5F5);
        root.setKeepScreenOn(true);
        int pad = dp(12);
        root.setPadding(pad, pad, pad, pad);

        TextView title = new TextView(this);
        title.setText("DCIMGrid 满探针 1.1-fullprobe");
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setGravity(Gravity.START);
        root.addView(title);

        TextView hint = new TextView(this);
        hint.setText("启动后自动运行；每行写 logcat 标签 " + TAG
                + "，同时写 fullprobe-<ts>.txt。\n"
                + "结果摘要行以 SUMMARY| 开头，末尾 DONE|file= 给出文件路径。");
        hint.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        hint.setPadding(0, dp(4), 0, dp(6));
        root.addView(hint);

        ScrollView scroll = new ScrollView(this);
        status = new TextView(this);
        status.setText("等待启动…");
        status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        status.setTypeface(Typeface.MONOSPACE);
        status.setTextIsSelectable(true);
        status.setPadding(dp(6), dp(6), dp(6), dp(6));
        status.setBackgroundColor(0xFFFFFFFF);
        scroll.addView(status);
        root.addView(scroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        rerun = new Button(this);
        rerun.setText("重新运行满探针");
        rerun.setAllCaps(false);
        rerun.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
        LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(56));
        rlp.topMargin = dp(8);
        root.addView(rerun, rlp);

        writeBtn = new Button(this);
        writeBtn.setText("写入 Hello World（旧测试）");
        writeBtn.setAllCaps(false);
        writeBtn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        LinearLayout.LayoutParams wlp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(48));
        wlp.topMargin = dp(6);
        root.addView(writeBtn, wlp);

        setContentView(root);

        rerun.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                startProbe("manual");
            }
        });
        writeBtn.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                confirmWrite();
            }
        });

        ui.postDelayed(new Runnable() {
            @Override
            public void run() {
                checkAndAutoRun();
            }
        }, 400);
    }

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }

    private String[] neededPermissions() {
        if (Build.VERSION.SDK_INT >= 34) {
            return new String[]{
                    Manifest.permission.READ_MEDIA_IMAGES,
                    Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED
            };
        }
        if (Build.VERSION.SDK_INT >= 33) {
            return new String[]{Manifest.permission.READ_MEDIA_IMAGES};
        }
        return new String[]{Manifest.permission.READ_EXTERNAL_STORAGE};
    }

    private boolean hasUsablePermission() {
        if (Build.VERSION.SDK_INT >= 33
                && checkSelfPermission(Manifest.permission.READ_MEDIA_IMAGES)
                == PackageManager.PERMISSION_GRANTED) {
            return true;
        }
        if (Build.VERSION.SDK_INT >= 34
                && checkSelfPermission(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
                == PackageManager.PERMISSION_GRANTED) {
            return true;
        }
        if (Build.VERSION.SDK_INT < 33
                && checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE)
                == PackageManager.PERMISSION_GRANTED) {
            return true;
        }
        return false;
    }

    private void checkAndAutoRun() {
        if (hasUsablePermission()) {
            startProbe("auto-granted");
            return;
        }
        status.setText("未检测到可用媒体权限，自动请求：\n"
                + "READ_MEDIA_IMAGES"
                + (Build.VERSION.SDK_INT >= 34
                ? " / READ_MEDIA_VISUAL_USER_SELECTED" : "")
                + "\n\n授权后会自动开始满探针。");
        try {
            requestPermissions(neededPermissions(), REQ_PERMS);
        } catch (Throwable t) {
            status.setText("requestPermissions 失败：" + t.getClass().getSimpleName()
                    + ": " + t.getMessage()
                    + "\n仍会尝试运行满探针（权限项会记录为 denied）。");
            startProbe("request-failed");
        }
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions,
                                           int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode != REQ_PERMS) {
            return;
        }
        StringBuilder sb = new StringBuilder("权限结果：\n");
        if (permissions != null) {
            for (int i = 0; i < permissions.length; i++) {
                boolean granted = grantResults != null && i < grantResults.length
                        && grantResults[i] == PackageManager.PERMISSION_GRANTED;
                sb.append(permissions[i]).append("=").append(granted).append('\n');
            }
        }
        sb.append("\n启动满探针；权限项会被记录到结果文件。");
        status.setText(sb.toString());
        startProbe("after-permission-result");
    }

    private void startProbe(String reason) {
        if (running) {
            return;
        }
        running = true;
        rerun.setEnabled(false);
        writeBtn.setEnabled(false);
        status.setText("满探针运行中（" + reason + "）…\n");
        Log.i(TAG, "ACTIVITY|probe-start|reason=" + reason);
        new Thread(new Runnable() {
            @Override
            public void run() {
                FullProbe.run(getApplicationContext(), reason,
                        new FullProbe.Callback() {
                            @Override
                            public void onStarted(final String file) {
                                lastFile = file;
                                ui.post(new Runnable() {
                                    @Override
                                    public void run() {
                                        status.setText("满探针运行中…\n文件：\n" + file + "\n");
                                    }
                                });
                            }

                            @Override
                            public void onProgress(final String msg) {
                                ui.post(new Runnable() {
                                    @Override
                                    public void run() {
                                        if (!running) {
                                            return;
                                        }
                                        status.setText(msg + "\n\n文件：\n" + lastFile + "\n");
                                    }
                                });
                            }

                            @Override
                            public void onDone(final String summary, final String file) {
                                ui.post(new Runnable() {
                                    @Override
                                    public void run() {
                                        running = false;
                                        rerun.setEnabled(true);
                                        writeBtn.setEnabled(true);
                                        lastFile = file;
                                        status.setText(summary
                                                + "\n\n文件：\n" + file
                                                + "\n\nlogcat 过滤：adb logcat -s DCIMGridFull:I");
                                        Toast.makeText(MainActivity.this,
                                                "满探针完成，结果已写文件", Toast.LENGTH_LONG).show();
                                    }
                                });
                            }
                        });
            }
        }, "fullprobe").start();
    }

    // ------------------------------------------------------------ legacy write
    private void confirmWrite() {
        if (running) {
            Toast.makeText(this, "满探针运行中，稍后再试", Toast.LENGTH_SHORT).show();
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle("写入 Hello World")
                .setMessage("将往 Download 写入一个 Hello World（11B），用于验证 SI 写拦截。\n\n"
                        + "补丁生效时应被拦截；未生效时会出现在 Download。")
                .setPositiveButton("写入", new DialogInterface.OnClickListener() {
                    @Override
                    public void onClick(DialogInterface d, int w) {
                        writeHelloWorld();
                    }
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void writeHelloWorld() {
        new Thread(new Runnable() {
            @Override
            public void run() {
                try {
                    ContentValues v = new ContentValues();
                    v.put(MediaStore.Downloads.DISPLAY_NAME, "Hello World");
                    v.put(MediaStore.Downloads.MIME_TYPE, "text/plain");
                    v.put(MediaStore.Downloads.RELATIVE_PATH, "Download/");
                    v.put(MediaStore.Downloads.IS_PENDING, 1);
                    Uri u = getContentResolver().insert(
                            MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
                    if (u == null) {
                        showWriteResult("BLOCKED\n\nMediaStore insert 返回 null。\n预期：补丁生效。");
                        return;
                    }
                    try (OutputStream os = getContentResolver().openOutputStream(u)) {
                        if (os == null) {
                            showWriteResult("BLOCKED\n\nopenOutputStream 返回 null。");
                            return;
                        }
                        os.write("Hello World".getBytes(StandardCharsets.UTF_8));
                    }
                    ContentValues done = new ContentValues();
                    done.put(MediaStore.Downloads.IS_PENDING, 0);
                    getContentResolver().update(u, done, null, null);
                    String extra = "";
                    try (Cursor c = getContentResolver().query(u,
                            new String[]{"_data", "relative_path", "_display_name"},
                            null, null, null)) {
                        if (c != null && c.moveToFirst()) {
                            extra = "\n_data=" + c.getString(0)
                                    + "\nrel=" + c.getString(1)
                                    + "\nname=" + c.getString(2);
                        }
                    } catch (Throwable ignored) {
                    }
                    showWriteResult("WROTE\n\nURI=" + u + extra
                            + "\n\n请到 Download 查看 Hello World。");
                } catch (Throwable t) {
                    showWriteResult("BLOCKED\n\n" + t.getClass().getName() + ": " + t.getMessage()
                            + "\n\n预期：补丁生效。");
                }
            }
        }, "manual-write").start();
    }

    private void showWriteResult(final String msg) {
        Log.i(TAG, "MANUALWRITE|" + msg.replace("\n", " | "));
        ui.post(new Runnable() {
            @Override
            public void run() {
                new AlertDialog.Builder(MainActivity.this)
                        .setTitle("写测试结果")
                        .setMessage(msg)
                        .setPositiveButton("关闭", null)
                        .show();
            }
        });
    }
}

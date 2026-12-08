# DCIMGrid 探针：满探针（1.2-fullprobe，保留） + 分身隔离探针（1.4-cloneprobe）

用于一次采集 SI 隔离 + 只授权 DCIM 时 DCIMGrid 读失败的全部链路证据。探针启动后自动运行，不依赖用户点“读取 DCIM”。

## 包 / 版本 / 签名

| 项 | 值 |
|---|---|
| 包名 | `dev.si.dcimgrid`（同包名、同签名，可直接覆盖安装并保留 SI 配置与权限） |
| 当前版本 | `versionCode 4 / 1.4-cloneprobe`（新增分身/克隆 G 段与 `CLONE|` 汇总行） |
| 旧版本 | `versionCode 3 / 1.2-fullprobe`（保留为 `probe/DCIMGrid-fullprobe.apk`，A–E 段） |
| 签名 keystore | `/root/workspace/si-probe-app/debug.keystore`（alias `androiddebugkey`，store/key pass 均为 `android`） |
| 证书 SHA256 | `14:26:36:32:5C:5B:D2:8D:02:42:2E:7B:83:AC:17:B8:3F:D3:A4:4D:27:CB:0A:04:BA:27:AC:20:AE:D5:9A:ED` |
| APK（工作区） | `probe/DCIMGrid-cloneprobe.apk`（新）/ `probe/DCIMGrid-fullprobe.apk`（旧） |
| 手机安装用 | `/sdcard/Download/DSH-Go/clone-diag/DCIMGrid-cloneprobe.apk`（诊断包内） |
| 新 APK sha256 | `98e1a092759615292911e6867590c77f6901fb0b12bcb7fc2194203d5d1f65a7` |
| 旧 APK sha256 | `4dd06e5d3feccb3f2ed24f62d2085c0b555632d774bb5682a4e4fce3d063bbd4` |

**分身/克隆场景请用 1.4-cloneprobe**：它在原有 A–E 探针之后新增 G 段（身份/是否分身、存储根、DCIM/Pictures 等目录直读、MediaStore 双 uri 矩阵与行转储、选择条件、files 模型、open 与真实图片直读、Provider 解析），并在 `SUMMARY` 后追加 `CLONE|` 汇总行。配套的一键收集脚本与用户说明见 [`tools/clone-diag/`](../tools/clone-diag/)。

## 安装

```sh
# 手机已连 adb 且已 root/可 adb install
adb install -r DCIMGrid-fullprobe.apk

# 或先 push 到手机，再用 MT 管理器点 APK 覆盖安装
adb push DCIMGrid-fullprobe.apk /sdcard/Download/DSH-Go/
```

注意：

- **不要卸载旧版**。卸载会清掉应用数据/已授予权限，也可能让 SI 侧该包的配置失效；必须用 `-r` 覆盖。
- 覆盖安装后首次打开会按系统版本自动申请媒体权限：
  - Android 13+：`READ_MEDIA_IMAGES`
  - Android 14+：同时申请 `READ_MEDIA_VISUAL_USER_SELECTED`（可选择“仅选中的照片”）
  - Android 12 及以下：`READ_EXTERNAL_STORAGE`
- 探针只**检查** `MANAGE_EXTERNAL_STORAGE`、`ACCESS_MEDIA_LOCATION`，不会主动申请；不需要给“所有文件访问”。

## 自动运行

1. 打开 App 后，如果已有可用媒体权限，约 0.4 秒后自动开始满探针。
2. 如果没有权限，App 会自动弹出权限框；`onRequestPermissionsResult` 返回后自动开始（允许或拒绝都会跑，权限结果会写进报告）。
3. 运行期间界面保持常亮；文件路径和当前阶段显示在界面上。
4. 只保留一个手动入口“重新运行满探针”，以及旧的“写入 Hello World（旧测试）”按钮。

不再需要点“读取 DCIM”。

## 结果输出

### 1. logcat

每行都调用 `Log.i("DCIMGridFull", line)`：

```sh
adb logcat -s DCIMGridFull:I
# root / MT 终端：
su -c 'logcat -d -s DCIMGridFull:I' | tail -n 500
```

### 2. 文件（UTF-8，每行 `KEY|VALUE` 或 `TEST|...`）

主路径：

```text
/storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-<ts>.txt
```

若主路径不可写（SI/挂载/权限问题），自动回退：

```text
/data/data/dev.si.dcimgrid/files/fullprobe-<ts>.txt
```

主文件在外部目录写入成功时，会额外写一份内部镜像，便于 root 读取：

```text
/data/data/dev.si.dcimgrid/files/fullprobe-<ts>.mirror.txt
```

文件末尾固定有：

```text
SUMMARY|query=...|open=...|thumb=...|direct=...|write=...
DONE|file=<实际主文件绝对路径>
```

`SUMMARY` 便于脚本 grep：

```sh
su -c 'cat /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt' \
  | grep -E '^(SUMMARY|DONE)\|'
```

## root 读取命令

优先从主路径读：

```sh
su -c 'ls -lt /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt 2>/dev/null | head'
su -c 'cat /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt'
```

如果 SI 命名空间下 `/storage` 看不到，用真实 backing 路径：

```sh
su -c 'ls -lt /data/media/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt 2>/dev/null | head'
su -c 'cat /data/media/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt'
```

回退到内部目录时：

```sh
su -c 'ls -lt /data/data/dev.si.dcimgrid/files/fullprobe-*.txt 2>/dev/null | head'
su -c 'cat /data/data/dev.si.dcimgrid/files/fullprobe-*.txt'
# 内部镜像
su -c 'cat /data/data/dev.si.dcimgrid/files/fullprobe-*.mirror.txt'
```

一次抓取到 PC：

```sh
adb exec-out su -c 'cat /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-<ts>.txt' > fullprobe.txt
# 或
adb shell su -c 'cat /data/media/0/Android/data/dev.si.dcimgrid/files/fullprobe-<ts>.txt' > fullprobe.txt
```

## 覆盖的测试项

| 段 | 内容 |
|---|---|
| A 身份/权限 | SDK、RELEASE、package、uid、targetSdk、version；`READ_MEDIA_IMAGES` / `READ_MEDIA_VISUAL_USER_SELECTED` / `READ_EXTERNAL_STORAGE` / `WRITE_EXTERNAL_STORAGE` / `MANAGE_EXTERNAL_STORAGE` / `ACCESS_MEDIA_LOCATION` 的 checkSelfPermission；AppOps `read_media_images`、`read_external_storage`、`manage_external_storage`、`legacy_storage`；`Environment.isExternalStorageManager()` |
| B mount | 解析 `/proc/self/mountinfo` 中含 `/storage/emulated`、`/mnt/user`、`/Android/data`、`/DCIM`、`/data/media` 的行；对 `/storage/emulated/0`、`/DCIM`、`/DCIM/Camera`、`/Android/data/dev.si.dcimgrid`、`/mnt/user/0/emulated/0/DCIM`、`/data/media/0/DCIM`、`/mnt/user/0/emulated/0`、App external files 目录做 `Os.stat`（dev/ino/uid/gid/mode/size）+ `File.exists/canRead/canWrite/isDirectory/length/getCanonicalPath` |
| C query | 7 个 URI：`MediaStore.Files.getContentUri("external")`、`"external_primary"`、`Files.getContentUri(VOLUME_EXTERNAL)`、`Files.getContentUri(VOLUME_EXTERNAL_PRIMARY)`、`Images.Media.getContentUri("external")`、`"external_primary"`、`Images.Media.EXTERNAL_CONTENT_URI`；projection 3 种（null、`_id`、16 列全列）；selection 7 种（null、`relative_path LIKE 'DCIM%'`、`media_type=1`、`_data LIKE '/storage/emulated/0/DCIM/%'`、`_data IS NULL`、`relative_path IS NULL`、`_data LIKE '/mnt/user/0/emulated/0/DCIM/%'`）。每个组合记录 getCount/扫描行数、`_data` 为 null/storage/mnt/data-media/other 的数量、`relative_path` null 数、media_type 分布、前 3 行所有列；每查询最多扫 200 行。另补 2 组 `ContentProviderClient("media").query` 和 2 组 `Bundle` query |
| D open | 从 DCIM 查询取前 3 个 `_id`（图片优先，否则回退任意文件）；对 `files`/`images` 卷的 `external_primary` 与 `external` 四种 base URI，分别测 `openInputStream`、`openFileDescriptor("r")`、`openAssetFileDescriptor("r")`、`openTypedAssetFileDescriptor("image/*")`、`loadThumbnail(Size(360,360))`、`MediaStore.setRequireOriginal(uri)+openInputStream`；记录 OK/字节数/bitmap 宽高/byteCount/fd/`/proc/self/fd/<fd>` readlink/size/length/异常完整摘要（class/message/stack/cause/suppressed）。再对 `_data` 做直接 `FileInputStream`、`Os.open`、`Os.stat`；`_data=null`、`/mnt/user`、`/storage`、`/data/media`、其他前缀均会记录 |
| E 写 | 自动 insert `Download/fullprobe-hello-<ts>.txt`（`IS_PENDING=1`，写 11B）；成功则 `update(IS_PENDING=0)` 后 `delete`；失败记录 exception/null。旧“写入 Hello World”按钮保留 |
| F 汇总 | 一行 `SUMMARY|query=ok/total|open=ok/total|thumb=ok/total|direct=ok/total|write=OK|NULL|FAIL|SKIP` |

## 构建与校验

```sh
cd /root/workspace/si-mount-fix-v2.2/probe
bash build.sh              # 需要 bash；脚本用了 pipefail
```

依赖：

- `/opt/android-sdk/platforms/android-35/android.jar`（javac/d8）
- `/usr/bin/aapt2`（link 时用 `platforms/android-30/android.jar` 作 include；本机 Debian aapt2 2.19 无法解析 android-35 资源表）
- `/opt/android-sdk/build-tools/35.0.0/d8`
- `/opt/android-sdk/build-tools/35.0.0/apksigner`
- `/usr/bin/zipalign`
- `/root/workspace/si-probe-app/debug.keystore`

产物：

```text
probe/DCIMGrid-fullprobe.apk
probe/build-fullprobe/apksigner-verify.txt
probe/build-fullprobe/badging.txt
probe/build-fullprobe/permissions.txt
probe/build-fullprobe/sha256.txt
```

手工复核：

```sh
/opt/android-sdk/build-tools/35.0.0/apksigner verify --print-certs DCIMGrid-fullprobe.apk
/usr/bin/aapt2 dump badging DCIMGrid-fullprobe.apk | head -5
sha256sum DCIMGrid-fullprobe.apk
```

期望：cert SHA256 与上表一致；`package: name='dev.si.dcimgrid' versionCode='3' versionName='1.2-fullprobe'`；旧 `DCIMGrid.apk` 未被覆盖。

## 如何重置

```sh
# 停止探针
adb shell am force-stop dev.si.dcimgrid

# 清空 App 数据（会清掉已授予的权限和内部报告；不会卸载包）
adb shell pm clear dev.si.dcimgrid

# 只删报告、不动权限：
adb shell su -c 'rm -f /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt'
adb shell su -c 'rm -f /data/media/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt'
adb shell su -c 'rm -f /data/data/dev.si.dcimgrid/files/fullprobe-*.txt'
```

需要重跑时直接点“重新运行满探针”，或重新打开 App（权限仍在时会自动跑）。

## 限制 / 注意

- 本 APK 只做探针采集，不修改 SI 配置、不安装到手机。缩略图和流只用于测试，最多读取前 2MB/解码 360px 缩略图，不保存到文件。
- 写测试只创建并尽量删除 `Download/fullprobe-hello-<ts>.txt`；如果 SI 拦截导致 insert 返回 null 或异常，不会落用户文件。旧按钮会留下 `Download/Hello World`，这是它原本的行为。
- logcat 有环形缓冲，超长时早期行可能被冲掉；**以文件为准**。
- 读取 `/proc/self/mountinfo`、`/proc/self/fd` 只发生在 App 自身进程；readlink 只针对刚打开过的 fd，不枚举系统 fd。
- 报告里包含包名、UID、路径和异常栈，发给他人前先脱敏。


## v1.2 必读修复

v1.1 的 `FULL_COLS/PICK_COLS` 误用了 `display_name`（MediaStore.Files 的正确列是 `_display_name`），导致 151 组 query 中 full projection 全失败，且 `collectPicks` 拿不到任何图片，`TEST|D` open/thumb/direct 变成 `0/0`，没有真正测到 C。

v1.2 已全部改为 `_display_name` 并重建（versionCode=3）。**必须覆盖安装 v1.2 后重跑 fullprobe**，v1.1 的 `SUMMARY|open=0/0` 不能用于根因判断。

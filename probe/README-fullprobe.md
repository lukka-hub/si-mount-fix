# 分身隔离探针（1.5-cloneprobe）

用于采集「多开/分身 + Rikka Storage Isolation（SI）」场景的证据：分身用户身份、存储根差异、目录直读、MediaStore 查询矩阵与行转储、多开授权相关选择条件、open 测试与 MediaProvider 解析。它是旧「DCIMGrid 满探针」的升级版，在 A–F 段之外新增 **G 段**与 `CLONE|` 汇总行。

## 包 / 版本 / 签名

| 项 | 值 |
|---|---|
| 包名 | `dev.si.dcimgrid` |
| versionCode | `5` |
| versionName | `1.5-cloneprobe` |
| minSdk / targetSdk | `29` / `35` |
| 签名 keystore | `/root/workspace/si-probe-app/debug.keystore`（alias `androiddebugkey`，store/key pass 均为 `android`） |
| 证书 SHA256 | `14:26:36:32:5C:5B:D2:8D:02:42:2E:7B:83:AC:17:B8:3F:D3:A4:4D:27:CB:0A:04:BA:27:AC:20:AE:D5:9A:ED` |
| APK（工作区） | `probe/DCIMGrid-cloneprobe.apk` |
| APK（手机目录） | `/sdcard/Download/DSH-Go/clone-diag-probe-tmp/DCIMGrid-cloneprobe.apk` |
| APK 大小 / sha256 | `41,363 B` / `0d5f5d0ff622b0bec7083b80cdd6b3bbeca37af9db299ab8d166bb7023004378` |

与旧 `DCIMGrid.apk` / `DCIMGrid-fullprobe.apk` 同包名、同签名、`versionCode` 单调递增（1 → 3 → 4 → 5），可直接 `-r` 覆盖安装并保留原 SI 配置和已授予权限；**不要卸载**。旧 `probe/DCIMGrid-fullprobe.apk`（versionCode 3 / 1.2-fullprobe）仅在仓库留档，不再作为交付物。

## 安装

```sh
# 方式 A：手机 root 通道（本机 rq；/sdcard 直接 pm install 可能因 fuse 上下文失败）
rq 'cp /sdcard/Download/DSH-Go/clone-diag-probe-tmp/DCIMGrid-cloneprobe.apk /data/local/tmp/cloneprobe.apk'
rq 'chmod 644 /data/local/tmp/cloneprobe.apk'
rq 'pm install -r /data/local/tmp/cloneprobe.apk'                    # user0
rq 'pm install -r --user 999 /data/local/tmp/cloneprobe.apk'         # 分身用户（若设备支持）

# 方式 B：PC + adb
adb push DCIMGrid-cloneprobe.apk /data/local/tmp/cloneprobe.apk
adb shell su -c 'chmod 644 /data/local/tmp/cloneprobe.apk'
adb shell su -c 'pm install -r /data/local/tmp/cloneprobe.apk'

# 方式 C：手机上用 MT 管理器 / 文件管理器直接点击 APK 覆盖安装
```

注意：

- **不要卸载旧版**。卸载会清应用数据/权限，也可能让 SI 侧该包的配置失效；必须 `-r` 覆盖。
- 覆盖安装后首次打开会按系统版本自动申请媒体权限：Android 13+ `READ_MEDIA_IMAGES`；Android 14+ 同时申请 `READ_MEDIA_VISUAL_USER_SELECTED`。**建议选「允许全部」，不要选“仅选中的照片”**（否则 MediaStore 只能看到被选中的图片）。
- `MANAGE_EXTERNAL_STORAGE`（所有文件访问）只**检查**不主动申请；目录直读（G 段 dir）与 MediaStore 是两条不同路径，若要让目录直读有数据，需要另行授予“所有文件访问”。
- 要让探针看到与目标应用（如分身微信）一致的视图，**探针分身应配置与目标应用相同的 SI 隔离/目录授权**；未隔离的探针只能作为对照。安装/授权/隔离配置的完整步骤见 `tools/clone-diag/README-CLONE-DIAG.md`。

## 自动运行

1. 打开 App 后，如果已有可用媒体权限，约 0.4 秒后自动开始运行。
2. 如果没有权限，App 会自动弹权限框；`onRequestPermissionsResult` 返回后自动开始（允许或拒绝都会跑，权限结果会写进报告）。
3. 运行期间界面保持常亮；文件路径和当前阶段显示在界面上。
4. 只保留一个手动入口“重新运行满探针”，以及旧的“写入 Hello World（旧测试）”按钮。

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
SUMMARY|query=ok/total|open=ok/total|thumb=ok/total|direct=ok/total|write=OK|NULL|FAIL|SKIP
CLONE|uid=..|user=..|is_clone=..|dcim_files=..|pictures_files=..|media_rows=..|media_open_ok=N/3
DONE|file=<实际主文件绝对路径>
```

`SUMMARY` 是旧版格式，**含义不变**。`CLONE` 是本版新增的汇总行（固定在 SUMMARY 之后、DONE 之前），字段口径：

- `uid`：探针进程 uid；`user`：`uid/100000`（0=机主，999=分身）；`is_clone`：`user != 0`。
- `dcim_files` / `pictures_files`：探针自身用户根 `/storage/emulated/<user>` 下 `DCIM`、`Pictures` 的**图片文件数**（扩展名 jpg/jpeg/png/gif/webp/heic，不是目录总条目）；`-1` 表示目录不存在或不可列。
- `media_rows`：`content://media/external_primary/images/media` 全投影扫描行数（最多 200 行，不是 getCount 总数）。
- `media_open_ok`：MediaStore 主 uri 前 3 行的打开成功数，分母固定 3（媒体不足 3 行时不是“失败”）。

### 3. `TEST|G|` 分身/隔离矩阵（本版新增）

| 行前缀 | 内容 |
|---|---|
| `TEST|G|identity` | uid / user_id / is_clone / pkg / pid / 进程名 |
| `TEST|G|root` | `/storage/emulated/0`、`/storage/emulated/<user>`、`getExternalStorageDirectory()` 的 exists/canRead/canWrite/canonical 等 |
| `TEST|G|dir` | 两个根下 DCIM、DCIM/Camera、Pictures、Download、Documents、Movies、Music：exists/canRead/总条目/图片数/前 5 个文件名 |
| `TEST|G|selfcheck` | G 段全投影列名在当前 MediaProvider 是否被接受（`res=OK/FAIL`、`self=probe-self`）；正常设备应为 OK |
| `TEST|G|ms` | 两个 Images URI 的 `投影=null` 与全投影 count/rows；`proj=RETRY` 表示探针列名被拒而走降级（正常路径不应出现） |
| `TEST|G|row` | 全投影前 10 行：`_id`、`_data`、`relative_path`、bucket、owner_pkg、mime、`_size` |
| `TEST|G|buckets` | 按 `bucket_display_name` 的前 20 组计数 |
| `TEST|G|sel` | `_data LIKE .../DCIM%`、`relative_path LIKE DCIM/%`、`Pictures/%` 的选择条件 count |
| `TEST|G|files` | `content://media/external_primary/file`、`content://media/external/file` × selection `null`/`media_type=1` |
| `TEST|G|open` / `fileopen` | 前 3 行 openFileDescriptor+AssetFileDescriptor 长度+读 16B；首个真实图片 FileInputStream 读 16B（无媒体行时输出 `res=SKIP`） |
| `TEST|G|provider` | `resolveContentProvider("media")` 的包名、`acquireContentProviderClient("media")` 是否成功 |
| `TEST|G|summary` | G 段汇总；`TEST|G|end` 结尾 |

另有 `TEST|C|selfcheck`（C 段列名/选择自检）与 `TEST|C|query|...|self=probe-self` 字段：**`self=probe-self` 表示探针自身列名/语法错误（不是 SI/provider 拒绝）**，正常设备应为 0。

### 4. A–F 旧段落

| 段 | 内容 |
|---|---|
| A 身份/权限 | SDK、RELEASE、package、uid、targetSdk、version；各媒体/存储权限 checkSelfPermission；AppOps；`Environment.isExternalStorageManager()` |
| B mount | `/proc/self/mountinfo` 中存储相关行 + 关键路径 `Os.stat` 与 File 检查 |
| C query | 7 个 URI（4 个 Files + 3 个 Images）× 3 种投影（null / `_id` / 全列）× 选择条件。**Files URI 可用 `media_type`；Images URI 不含 `media_type`（改用 `mime_type LIKE 'image/%'`）**；每个组合记录 getCount/扫描行数、`_data` 前缀分布、relative_path null 数、media_type 分布、前 3 行所有列；另 2 组 ContentProviderClient + 2 组 Bundle query |
| D open | 前 3 个 `_id` 对 files/images 卷 base URI 测 openInputStream/openFileDescriptor/openAssetFileDescriptor/openTyped/loadThumbnail/setRequireOriginal；再对 `_data` 做直接 FileInputStream/Os.open/Os.stat |
| E 写 | insert `Download/fullprobe-hello-<ts>.txt`（IS_PENDING=1，写 11B）→ update → delete；旧“写入 Hello World”按钮保留 |
| F 汇总 | `SUMMARY|...` 行（格式同旧版） |

## root 读取命令

```sh
# 内部镜像最稳（外部路径被 SI 命名空间遮住时也能读）
su -c 'ls -lt /data/data/dev.si.dcimgrid/files/fullprobe-*.mirror.txt | head'
su -c 'cat /data/data/dev.si.dcimgrid/files/fullprobe-<ts>.mirror.txt'

# 主路径（未隔离/可读时）
su -c 'ls -lt /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt 2>/dev/null | head'
su -c 'ls -lt /data/media/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt 2>/dev/null | head'

# 抓关键行
su -c 'grep -E "^(SUMMARY|CLONE|DONE)\|" /data/data/dev.si.dcimgrid/files/fullprobe-<ts>.mirror.txt'
su -c 'grep -E "TEST\|G\|(identity|root|dir|ms|selfcheck)|TEST\|C\|(selfcheck|query)" /data/data/dev.si.dcimgrid/files/fullprobe-<ts>.mirror.txt'
```

## 构建与校验

```sh
cd /root/workspace/si-mount-fix-v2.2
ANDROID_SDK_ROOT=/root/workspace/tools/sdk \
LINK_JAR=/root/workspace/tools/sdk/platforms/android-35/android.jar \
bash probe/build.sh
```

依赖（本机 arm64 环境）：

- `java` / `javac`（编译与 d8.jar 运行；`-source 8 -target 8`，`-bootclasspath` 用 API35 扩展 `android.jar`）
- `d8`：便携 build-tools 的 `lib/d8.jar`（D8 8.6.2，纯 Java）
- `aapt2` / `zipalign` / `apksigner`：Debian/Ubuntu arm64 包（aapt2 2.19）。本机官方 build-tools 是 x86-64 无法执行；aapt2 2.19 解析不了 API35 扩展 jar 的资源表时，`build.sh` 会自动回退 `platforms/android-23/android.jar` 做清单/资源链接（`javac`/`d8` 仍用 API35 jar），日志会打印 `warn: used fallback resource jar ...`。
- 签名 keystore：`/root/workspace/si-probe-app/debug.keystore`

产物：

```text
probe/DCIMGrid-cloneprobe.apk
probe/build-cloneprobe/apksigner-verify.txt
probe/build-cloneprobe/badging.txt
probe/build-cloneprobe/permissions.txt
probe/build-cloneprobe/sha256.txt
```

手工复核：

```sh
/usr/bin/apksigner verify --print-certs probe/DCIMGrid-cloneprobe.apk | head -1
aapt2 dump badging probe/DCIMGrid-cloneprobe.apk | head -5
sha256sum probe/DCIMGrid-cloneprobe.apk
```

期望：cert SHA256 与上表一致；`package: name='dev.si.dcimgrid' versionCode='5' versionName='1.5-cloneprobe'`、`targetSdkVersion:'35'`；sha256 为 `0d5f5d0f…3004378`（若源码再改动则重新生成，不要用旧值）。

## 如何重置

```sh
# 停止探针
adb shell am force-stop dev.si.dcimgrid        # 分身：am force-stop --user 999 dev.si.dcimgrid

# 清空 App 数据（会清掉已授予的权限和内部报告；不会卸载包）
adb shell pm clear dev.si.dcimgrid

# 只删报告、不动权限：
adb shell su -c 'rm -f /storage/emulated/0/Android/data/dev.si.dcimgrid/files/fullprobe-*.txt'
adb shell su -c 'rm -f /data/data/dev.si.dcimgrid/files/fullprobe-*.txt'
```

需要重跑时直接点“重新运行满探针”，或重新打开 App（权限仍在时会自动跑）。

## 限制 / 注意

- 本 APK 只做探针采集，不修改 SI 配置、不安装到手机。缩略图和流只用于测试，最多读取前 2MB/解码 360px 缩略图，不保存到文件。
- 写测试只创建并尽量删除 `Download/fullprobe-hello-<ts>.txt`；如果 SI 拦截导致 insert 返回 null 或异常，不会落用户文件。旧按钮会留下 `Download/Hello World`，这是它原本的行为。
- logcat 有环形缓冲，超长时早期行可能被冲掉；**以文件为准**。
- 读取 `/proc/self/mountinfo`、`/proc/self/fd` 只发生在 App 自身进程；readlink 只针对刚打开过的 fd，不枚举系统 fd。
- 报告里包含包名、UID、路径、文件名和异常栈，发给他人前先脱敏。
- 若设备媒体库为空（MediaStore count=0），`TEST|D` 的 open/thumb/direct 与 `TEST|G|open/fileopen` 会输出 `0/0` 或 `SKIP`，这是数据为空而非探针失败；此时 C/G 的查询矩阵与 `TEST|G|dir` 目录扫描仍有判读价值。

## 版本修复记录

- **v1.2（versionCode 3）**：修复 v1.1 误用 `display_name`（正确列 `_display_name`）导致 full projection 全失败的问题。
- **v1.4（versionCode 4）**：新增 G 段（分身/存储根/目录扫描/MediaStore 矩阵/选择条件/files 模型/open/provider）与 `CLONE|` 汇总行。
- **v1.5（versionCode 5，本版）**：修复 B1——`FULL_COLS` 误用 `"size"`/`"date_taken"`（正确 `_size`/`datetaken`），且对 Images URI 使用 `media_type` 投影/选择（Images 表无此列）导致 C 段 59 条查询“假 FAIL”、SUMMARY `query=92/151` 失真、G 段 full 投影恒 `RETRY`。本版按 URI 类型拆分投影/选择（Files 用 `media_type`，Images 改用 `mime_type LIKE 'image/%'`），新增 `TEST|C|selfcheck` / `TEST|G|selfcheck` 与 `self=probe-self` 字段把“探针自身错误”和“SI/provider 拒绝”分开；保留投影降级兜底（正常路径不应触发）。**v1.4 及更早报告的 `SUMMARY|query=92/151`、C 段 FAIL、G 段 RETRY 不应作为 SI 证据使用。**

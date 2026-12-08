# 多开/分身隔离诊断包（clone-diag）

用于收集「多开/分身应用 + Storage Isolation（SI，存储空间隔离）+ si-mount-fix 分身隔离」问题的诊断材料。你在自己设备上跑一遍，把输出发回即可，不需要懂代码。

## 一、这个包解决什么

社区反馈中，多开/分身隔离有三类现象：

1. 分身应用能出现在 SI 的应用列表里（这部分正常）。
2. 给分身应用（如微信分身）授予「可访问文件夹」里的主空间 `DCIM` / `Pictures` 后，分身微信的图片选择器里文件夹存在，但里面是空的（不显示图片）。
3. SI 的「自定义（只作用于此应用）」文件夹选择器，根目录定位到分身空间，而不是主空间。

症状与 ROM、Android 版本、SI 版本、分身实现方式、授权目录组合都有关。这个包会把关键证据一次采集齐，便于我们定位是哪一层出的问题。

## 二、包内容

| 文件 | 作用 |
|---|---|
| `DCIMGrid-cloneprobe.apk` | 探针 App（包名 `dev.si.dcimgrid`，签名与旧版相同，可直接覆盖安装）。启动后自动采集：身份/是否分身、存储根、DCIM/Pictures 等目录的可读性与图片数、MediaStore 查询结果与每行 `_data`、打开图片、Provider 解析、挂载视图等，报告写入 App 自己的 files 目录。 |
| `clone-diag.sh` | root 收集脚本。自动收集设备/模块/SI 版本、用户列表、SI 配置、分身应用挂载、探针报告、过滤后的 logcat，并打包。 |
| `README-CLONE-DIAG.md` | 本说明。 |
| `SHA256SUMS` | 文件校验。 |

## 三、准备

- 手机已 root（Magisk / KernelSU 均可）。
- 已装 Storage Isolation（SI）与 si-mount-fix 模块（建议 v2.2.4 及以上）。
- 系统里有「应用分身 / 多开」功能，并且已经开了目标应用的分身（如微信分身）。
- 手机上有 root 终端（如 MT 管理器、Termux + su、或 adb root shell）。下文以 MT 管理器为例。

### 1. 安装探针 App（重要）

1. 用 MT 管理器点击 `DCIMGrid-cloneprobe.apk` 安装（**覆盖安装**，不要卸载旧版；同签名，可保留配置）。
2. 打开一次「DCIMGrid 探针」，按提示允许「照片和视频」权限；看到界面开始跑测试即可。
3. **在系统「应用分身」里给这个探针 App 也创建分身**（如果还没有）——这一步很关键：只有分身版本的探针才能测到分身里的 MediaStore/存储视图。分身创建后，打开一次「分身版探针」，允许同样的媒体权限。

> 如果你的系统不支持给这个 App 开分身，也请继续跑脚本：机主版本报告 + 配置/挂载证据仍有用，只是 MediaStore 部分会缺分身视角。

### 2. 复现现象（跑脚本前完成，并截图）

按你反馈问题的路径操作一遍，同时截图：

- **截图 A**：SI 应用列表里能看到「微信 - 分身/用户 999」这类条目。
- **截图 B**：给分身微信开启隔离，并在「可访问文件夹」勾选主空间的 `DCIM`、`Pictures` 等（如果模板里没有，用「自定义」添加）；然后打开分身微信 → 聊天 → 发送图片，停在图片选择器（能看到文件夹列表/空占位的界面）。
- **截图 C**：SI 里打开「自定义（只作用于此应用）」的文件选择器，停在根目录（能看到它定位到分身空间还是主空间）。

### 3. 运行收集脚本

把 `clone-diag.sh` 拷到手机（例如 `/sdcard/Download/DSH-Go/clone-diag/`），在 MT 管理器里以 root 执行：

```sh
su -c 'sh /sdcard/Download/DSH-Go/clone-diag/clone-diag.sh --pkg com.tencent.mm'
```

说明：

- `--pkg` 指定要重点收集的分身应用（可多次，例如 `--pkg com.tencent.mm --pkg com.tencent.mobileqq`）；不指定时会自动列出分身用户下的第三方应用，并默认关注微信（如果存在）。
- 脚本会自动启动机主与分身里的探针 App，等报告生成；期间屏幕可能被探针前台占用十几秒，属正常。
- 脚本**只读**系统状态、不改 SI 配置、不上传、不删除数据；唯一的动作是启动探针并打包诊断材料。
- 想跳过自动启动探针（比如你想自己先点开分身探针再收集），加 `--no-start`。

### 4. 发回结果

脚本结束会打印输出目录，通常为：

```text
/sdcard/Download/DSH-Go/clone-diag-<时间戳>/
```

把**整个目录**（或同目录下 `clone-diag-<时间戳>.tar`）发回，并附上截图 A/B/C 和一段文字说明：

- 设备型号、ROM 名称与版本、Android 版本；
- 分身是哪个应用、分身用户编号（SI 列表里显示的「用户 999」之类）；
- 授权了哪些文件夹（DCIM / Pictures / 自定义路径等）；
- 关掉分身隔离后，同一选择器是否恢复正常（如果方便验证）。

## 四、测试用例（建议按顺序执行，能省很多来回）

| 编号 | 步骤 | 期望（正常） | 异常时记录 |
|---|---|---|---|
| A | 在 SI 里查看应用列表，找分身应用条目 | 出现「应用 - 用户 999」条目，可开启/关闭 | 截图；脚本 `04-users.txt`、`05-packages-user999.txt`、`07-si-config-entries.txt` |
| B | 给分身微信勾选主空间 `DCIM`/`Pictures`，再打开分身微信的图片选择器 | 能看到主空间照片，可发送 | 截图（空文件夹/占位）；脚本 `10-probe-user999-*.txt`（`TEST|G|media`、`CLONE|` 行）、`13-logcat.txt` |
| C | 打开 SI「自定义（只作用于此应用）」文件选择器 | 根目录应是主空间 `/storage/emulated/0` | 截图；脚本 `11-mounts.txt`、`03-si-configuration.json` |
| D（对照） | 对**机主版**微信做同样的授权，打开机主微信图片选择器 | 正常显示主空间照片 | 截图；对比 B 的探针报告（机主 vs 分身） |
| E（对照，可选） | 关闭分身隔离（SI 里关闭该分身条目）后重复 B/C | 记录是否变化（用于判断问题是否由隔离引入） | 截图 + 文字说明 |
| F（可选） | 重启手机后再看 B/C 与 SI 状态 | 状态保持，问题依旧/消失 | 说明 + 脚本重跑一份 |

## 五、结果怎么读（给反馈者/维护者）

脚本生成的 `14-summary.txt` 是摘要，重点看：

- `clone users:` 是否识别到分身用户（如 `999`）；
- `09-probe-installed.txt`：分身用户里是否装上了探针（`installed`）；
- 分身探针报告的 `CLONE|...|media_rows=N|`：
  - `media_rows=0` 表示分身 App 通过 MediaStore 查不到图片（与 B 现象吻合）；
  - 若 `media_rows>0` 但图片打不开，看 `TEST|G|open` 行；
- `11-mounts.txt`：分身进程的挂载视图，重点看 `/storage/emulated/0/DCIM`、`Pictures` 是否存在、来源是 `/999/...` 还是 `/0/...`；
- `07-si-config-entries.txt`：SI 配置里分身用户的条目（是否 enabled、`mount_dirs.template_ids`/`custom_dirs` 是否包含 PHOTOS 等）；
- `13-logcat.txt`：`MultiApp`（分身重定向）、`MediaProvider`（查询过滤）、`StorageRedirectNative`（挂载）相关行。

## 六、隐私说明

- `03-si-configuration.json` 含 SI 的包名清单与授权目录；`13-logcat.txt` 可能含应用包名、文件路径；截图可能含照片缩略图。
- 脚本不联网、不上传；所有数据只保存在 `/sdcard/Download/DSH-Go/clone-diag-<时间戳>/`，发送前你可以先打开检查。
- 如果包名信息敏感，可只发 `14-summary.txt`、`10-probe-*`、`11-mounts.txt`、`12-storage-overview.txt` 与截图。

## 七、常见问题

- **脚本提示“需要 root”**：请在 MT 管理器里用 root 权限执行，或 `su -c 'sh ...'`。
- **分身里没生成探针报告**：确认分身版探针已安装并允许了「照片和视频」权限；部分 ROM 不给第三方 App 开分身，可跳过（仍会收集配置/挂载证据）。
- **探针报告没有 `TEST|G|` 段**：说明装的是旧版探针（v1.2），请先覆盖安装本包的 `DCIMGrid-cloneprobe.apk`（versionCode 4）。
- **脚本卡住/报错**：把 `collect.log` 一起发回即可。

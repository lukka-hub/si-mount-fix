# 多开/分身隔离诊断包（clone-diag kit v1.5）

用于收集「多开/分身应用 + Storage Isolation（SI，存储空间隔离）+ si-mount-fix 分身隔离」问题的诊断材料。你在自己设备上跑一遍，把输出目录和截图发回即可，不需要懂代码。

> v1.5 相对 v1.4：新增**症状现场快照**（截图/UI dump/前台 Activity/SI 进程上下文）、**目标分身进程命名空间实读**（不只看探针自己的视图）、**关键日志拆分**（MediaProvider/MultiApp/Picker 与普通应用日志分开）、**探针报告完整性/版本/权限基线**标注、**探针为分身用户安装**（可选）。同时要求探针 App 本身也在分身里创建并运行（症状 2 的关键）。

## 一、这个包解决什么

社区反馈中，多开/分身隔离有三类现象：

1. 分身应用能出现在 SI 的应用列表里（这部分正常）。
2. 给分身应用（如微信分身）授予「可访问文件夹」里的主空间 `DCIM` / `Pictures` 后，分身微信的图片选择器里文件夹存在，但里面是空的（不显示图片）。
3. SI 的「自定义（只作用于此应用）」文件夹选择器，根目录定位到分身空间，而不是主空间。

## 二、包内容

| 文件 | 作用 |
|---|---|
| `DCIMGrid-cloneprobe.apk` | 探针 App（包名 `dev.si.dcimgrid`，versionCode 5 / 1.5-cloneprobe，签名不变可覆盖安装）。启动后自动采集：身份/是否分身、存储根、目录直读、MediaStore 查询与行转储、打开图片、Provider 解析、挂载视图，报告写到 App 自己的 files 目录。 |
| `clone-diag.sh` | root 收集脚本。自动收集设备/模块/SI 版本、用户列表、SI 配置、分身应用配置与权限、目标应用**进程命名空间实读**、探针报告、症状现场截图/UI dump、分类日志，并打包。 |
| `README-CLONE-DIAG.md` | 本说明。 |
| `KIT-VERSION.txt` / `SHA256SUMS` | 版本与校验。 |

## 三、准备

- 手机已 root（Magisk / KernelSU 均可）。
- 已装 Storage Isolation（SI）与 si-mount-fix 模块（建议 v2.2.4 及以上）。
- 系统里有「应用分身 / 多开」功能，并且已开了目标应用的分身（如微信分身）。
- 手机上有 root 终端（如 MT 管理器、Termux + su、或 adb root shell）。

### 1. 安装探针 App（重要）

1. 用 MT 管理器点击 `DCIMGrid-cloneprobe.apk` 安装（**覆盖安装**，不要卸载旧版；同签名，保留配置）。
2. 打开一次「分身隔离探针」，允许「照片和视频」全部权限（不要选「仅选中的照片」）；如果系统提示「所有文件访问」，允许也无妨。
3. **在系统「应用分身」里给这个探针 App 也创建分身**，然后打开分身版探针，同样允许全部媒体权限。
   - 只有分身版探针才能给出「分身视角」的 MediaStore 报告（症状 2 的关键）。
   - 给探针开分身会让 SI 自动给分身用户生成一条 `dev.si.dcimgrid`（flags=0）条目，这是正常的，不影响其它应用配置。
4. 可选：在 SI 里对**探针分身**做与目标应用相同的隔离/授权（只在你想让探针复刻微信的授权状态时需要；不做也可以，脚本会用 `11` 直接读目标分身进程的命名空间）。注意探针分身若被隔离、又没有授权 DCIM/Pictures，它的 G 段目录会是 0，这**不代表**目标应用也是 0。

### 2. 复现现象（跑脚本前完成，并截图）

按你反馈问题的路径操作一遍，然后**在选择器/空占位界面停留**，再截图：

- **截图 A**：SI 应用列表里能看到「微信 - 用户 999」这类分身条目。
- **截图 B**：分身微信 → 聊天 → 发送图片，停在图片选择器（能看到文件夹列表/空占位），截图要包含**路径/面包屑或文件夹名**。
- **截图 C**：SI 里「可访问文件夹」展开给分身微信看，截一张**授权界面**（显示勾了哪些模板/自定义目录、作用于哪个用户条目）。
- **截图 D**：打开「自定义（只作用于此应用）」的文件选择器，截一张根目录（包含可见路径/面包屑）。

## 四、运行收集脚本

把整个目录拷到手机（例如 `/sdcard/Download/DSH-Go/clone-diag/`）。**在截图 B/C/D 的界面还开着时**，以 root 运行：

```sh
su -c 'sh /sdcard/Download/DSH-Go/clone-diag/clone-diag.sh --pkg com.tencent.mm'
```

- `--pkg` 指定要重点收集的分身应用（可多次）；不指定时自动取分身用户下第三方应用（最多 20 个）并优先微信。
- 探针未装到分身用户时，可加 `--install-probe` 让脚本尝试用包内 APK 给分身用户安装（会弹系统安装确认；同签名覆盖安装，不卸载）。也可以按第三节手动在「应用分身」里创建。
- 脚本会自动启动机主与分身里的探针 App（会弹权限框就先允许），等报告生成；期间前台的截图/UI dump 会先抓，之后探针会短暂切前台（约 10-90 秒/用户）。
- 脚本**只读**系统状态、不改 SI 配置、不上传、不删除数据；额外动作只有：启动/停止探针、可选安装探针、截图/UI dump、打包。

## 五、发回结果

脚本结束会打印输出目录：

```text
/sdcard/Download/DSH-Go/clone-diag-<时间戳>/
```

把**整个目录**（或同目录下 `clone-diag-<时间戳>.tar`）发回，附截图 A–D 和一段说明：

- 设备型号、ROM 名称与版本、Android 版本；
- 分身是哪个应用、分身用户编号（SI 列表里的「用户 999」之类）；
- 授权了哪些文件夹（DCIM / Pictures / 自定义路径），是模板还是自定义；
- 关闭分身隔离后同一选择器是否恢复（如果方便验证）。

## 六、测试用例（建议按顺序，能省很多来回）

| 编号 | 步骤 | 期望（正常） | 异常时重点看 |
|---|---|---|---|
| A | 在 SI 里查看应用列表，找分身应用条目 | 出现「应用 - 用户 999」条目，可开启/关闭 | 截图 A；`04-users.txt`、`05-packages-user999.txt`、`07-si-config-entries.txt` |
| B | 给分身微信勾选主空间 `DCIM`/`Pictures`，打开分身微信图片选择器并停留 | 能看到主空间照片，可发送 | 截图 B；`10-probe-user999-*`（`TEST|A|` 权限基线、`TEST|G|ms`、`CLONE|`）、`11-mounts.txt` 的 `read|` 行、`16-critical-logcat-before.txt` |
| C | 打开 SI「可访问文件夹 → 自定义（只作用于此应用）」文件选择器并停留 | 根目录应是主空间 `/storage/emulated/0` | 截图 C/D；`15-ui-start.png`、`15-ui-state.txt`、`15-ui-process.txt`、`11-mounts.txt` 的 `si-proc` 段 |
| D（对照） | 对**机主版**微信做同样授权，打开机主微信图片选择器 | 正常显示主空间照片 | 截图；`10-probe-user0-*` 与 `10-probe-user999-*` 对照 |
| E（对照，可选） | 先跑一次本脚本，再关闭分身隔离，再跑一次本脚本 | 记录两者差异（判断问题是否由隔离引入） | 两个 `clone-diag-*` 目录一起发回；**不要先关闭再跑第一次**，否则丢失"开启但空"的原始配置 |
| F（可选） | 重启手机后再跑一次 B/C | 状态保持，问题依旧/消失 | 重启前后各一份目录 |

## 七、结果怎么读（给反馈者/维护者）

重点看 `14-summary.txt`（脚本已把关键行抽出来）：

1. **探针报告前提**：先看 `== 探针安装 ==` 与每份报告的 `VERSION_NAME`（应为 `1.5-cloneprobe`）、`TEST|A|` 权限、`REPORT_INCOMPLETE/NO_DONE/HAS_FATAL/OLD_PROBE_VERSION` 标记。出现 `CLONE_PROBE_MISSING user=999` 说明分身里没跑成探针，症状 2 的 MediaStore 证据不完整，请按第三节再装/开一次分身探针。
2. **分身微信能否读到主空间目录**：`11-mounts.txt` 里找 `pkg=com.tencent.mm ... user=999`，看：
   - `read|path=/storage/emulated/0/DCIM|exists=true|entries=N|media=M`（N/M>0 表示分身进程在自己的命名空间能读到主空间 DCIM）；
   - `read|path=/storage/emulated/999/DCIM|...`（分身自身存储，通常为空）；
   - `TARGET_NOT_RUNNING pkg=com.tencent.mm` 表示目标分身没在运行，需要保持选择器/应用前台后重跑。
3. **MediaStore 层**：`10-probe-user999-*` 的 `TEST|G|ms` 行看 `count`；`CLONE|` 行看 `media_rows`。注意：
   - `media_rows=0` **不能单独说明隔离问题**——它可能来自探针自身权限/隔离配置（探针≠微信）或媒体库本身为空；必须结合 `TEST|A|` 权限、机主对照、`11` 命名空间实读一起看。
   - `12-storage-overview.txt` 是 **root 视角的真实文件数**，不代表分身/微信能看到或 MediaStore 有索引；两者不能混用。
4. **症状 3（选择器根目录）**：`15-ui-state.txt` 的 top activity、`15-ui-start.png`、`15-ui-dump.xml`（可见文本/路径）、`15-ui-process.txt`（SI UI / 文档选择器进程的 uid/user/root/mountinfo）；结合截图 C/D 的路径信息。
5. **日志**：`16-critical-logcat-before.txt`/`18-critical-logcat-after.txt` 已过滤 `StorageRedirect|MultiApp|MediaProvider|Picker|DocumentsUI|ExternalStorageProvider|Filtering owner|CrossUser` 等关键词；`13-app-logcat.txt` 是目标应用/探针的普通上下文日志。脚本运行前请保持在出问题的界面，日志才落在缓冲区内。

## 八、隐私说明

- `03-si-configuration.json` 含 SI 包名清单与授权目录；`10-probe-*` 含真实文件名/路径/媒体行；`01-module.txt` 含模块日志（可能有包名）；`13/16/18` 日志与**截图**可能包含照片缩略图、聊天/应用内容。
- 脚本不联网、不上传；数据只保存在 `/sdcard/Download/DSH-Go/clone-diag-<时间戳>/`。发送前可先打开检查；也可只发 `14-summary.txt`、`10-probe-*`、`11-mounts.txt`、`15-ui-*` 与截图。

## 九、常见问题

- **提示"需要 root"**：请用 MT 管理器以 root 执行，或 `su -c 'sh ...'`。
- **分身里没生成探针报告**：确认分身版探针已安装并允许全部媒体权限；可加 `--install-probe` 或在系统应用分身里手动创建。
- **`uiautomator dump` 失败**：部分 ROM 禁用；脚本会跳过，不影响其它证据（截图仍在）。
- **报告没有 `TEST|G|` 段或 VERSION_NAME 不是 1.5-cloneprobe**：装的是旧探针，请用本包 APK 覆盖安装。
- **探针打开就闪退/无报告**：可能被系统分身策略拦截，把 `collect.log` 与 logcat 发回即可。
- **脚本卡住/报错**：把 `collect.log` 一起发回。

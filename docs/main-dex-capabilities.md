# v2.2 main.dex 能力说明

适用：Storage Isolation 8.8.1.r3684 / 增强模块 v29.0.1（versionCode 89），Android 15/16/17（SDK 35/36/37）。  
同一份 `main.dex`（101,488 B / `5e45e38d…`，v2.2.5 更新；相对上一公开版 v2.2.4 的 101,308 B /
`791d8433…`），运行时按系统能力探测，不按 SDK 拆资产。

## 一句话

在 **MediaProvider / DownloadProvider 这一层**补上 SI 沙箱的读写检查：隔离应用可以继续访问自己的沙箱目录，但不能借 provider 读取、列出、删除、写入授权范围外的共享存储文件。

## 读：被拒绝的路径

| 读入口 | 行为 |
|---|---|
| `MediaStore.Files.external_primary` 查询 | 授权外返回 0 行；不再泄漏 DCIM 全量（`relative_path` 为 NULL 的旧行按 `_data` 回退判定） |
| Images / Video / Audio / Downloads / Files 的 collection query | 授权外 0 行 |
| item URI 的 `_data` 查询 | 不保证按允许目录过滤：可能返回授权外行的 `_data` 等元数据（见“已知限制”）；文件内容仍由 open guard 拒绝 |
| `openFile` / `openAssetFile` / `openTypedAssetFile` | 授权外抛 `SecurityException`，或打开后按 fd 复核关闭 |
| `openInputStream` / `openOutputStream` | 同上，由底层 open 路径拦截 |
| `openFileDescriptor` / `openAssetFileDescriptor` / `openTypedAssetFileDescriptor` | fd 路径不在允许范围时拒绝；错误信息 `SI provider guard: fd outside allowed scope` |

判定以 **fd 的实际路径**为准（`/proc/self/fd` readlink），不只看 URI 字符串。
`/storage/self/primary`、`/mnt/user/0/emulated`、`/data/media/0`、`/sdcard` 会归一化为 `/storage/emulated/<user>/...` 后再按允许目录比对；
`/storage/<UUID>`、`/mnt/media_rw/<UUID>` 等外置卷的 item `_data` 预检返回“未知”（不再直接拒），先走 `/file/<id>` fallback，最终交 **fd 实际路径**复核；
fd 为外置卷时只在预检未知（`-1`，SD/UUID 的 `_data`）或 owner 命中时放行，依赖 SI 对该卷的 namespace 治理；若 SI 未把 SD 卷纳入 namespace，
隔离应用可能读到该卷更多文件——这是 v2.2.3 的已知边界（真机无 SD 卡，未实测）。

### 分身用户（v2.2.5 起）

部分 ROM 的多开/分身应用运行在独立用户下（当前适配用户 999），但分身进程里的 MediaProvider 仍会把
`_data`/fd 上报为机主空间路径 `/storage/emulated/0/...`。旧版按 `/storage/emulated/<user>/` 拼
允许目录前缀，分身用户的判定因此恒不匹配，表现为系统图片/文件选择器、相册、缩略图读不到**已授权**
目录。v2.2.5 新增 `r.h(String,int)`：仅当 `user == 999` 且路径以 `/storage/emulated/0/` 开头时，
把前缀改写为 `/storage/emulated/999/` 再交给允许目录/owner 判定；调用点在 `r.c` 两处（`_data` 经
`r.f` 归一化后）与 `r.d` 一处（fd 路径复核前）。机主（user 0）及其它用户的判定完全不变。

这修的是 provider guard 的**判定路径**，不改变 SI 的允许目录挂载源：按路径直读（不经 MediaProvider）
仍受 SI 挂载源限制，**不是分身隔离的完整修复**；本次恢复的主要是媒体选择器、相册列表与缩略图路径。

## 写：被拒绝的路径

| 写入口 | 行为 |
|---|---|
| `MediaStore` insert（Images/Video/Audio/Downloads/Files） | 授权外返回 `null`，不落盘 |
| `bulkInsert` | 授权外返回 0 |
| `applyBatch` | 路径改写失败时整批拒绝，抛 `SecurityException` |
| `delete` | 授权外不删除；返回 0 或拒绝 |
| `update` 的 `_data` / `relative_path` / 放置位置 | 越界拒绝；只有 `_data` 的 update fail-closed |
| DownloadProvider insert/update | 规范化 hint、拒绝 `..`；越界不写 |
| `openFile` / `openAssetFile` 的 `wt` / `rwt` | 授权外、且路径不可判定时 **open 前拒绝**，避免先 truncate |
| 直接路径写 `/storage/emulated/0/DCIM`、`Download` | SI 沙箱内只写沙箱；真实 `/data/media/0` 不落盘 |

已知边界：`w` 模式（不带 `t`）在路径不可判定时仍可能先创建空文件，再由 fd 复核关闭；不会写入内容，但不是“零副作用”。`q0.b` 的 update placement 检查偏严，部分合法 rename/move 会被 `rows=0`；这是 fail-closed 取舍，不是漏放。

## 为存储空间提供的保留下来的能力

- **应用列表**：Android 17 `PackageInfoList → List` 适配，修复 SI 空列表；A15/16 继续兼容 `ParceledListSlice`。
- **MediaProvider 导出规则**：accessible 目录、observer 的 source→target 在 insert/update 生效；`relative_path` 越界拒绝/改写。
- **applyBatch**：Media/Download 批量 insert/update 逐 op 改写；back-reference 整批拒绝。
- **DownloadProvider**：`v.f` hint 规范化、拒绝 `..`、`/my_downloads` 前缀、批量 insert。
- **ServiceManager**：A15/16/17 的 `getService2` / `checkService2` / `ServiceWithMetadata` 形态适配。
- **自身目录与允许目录**：SI 沙箱目录、`Android/data|media|obb/<pkg>`、配置的 accessible 目录、`mount_dirs`、observer 仍正常读写；query 允许集与 open 判定对齐（e/f/g/h）。
- **owner/pending**：`owner_package_name` 命中调用包（或 pending 行）的条目直接放行（v2.2.3 起）。
- **缩略图缓存**：`pre != 0` 且路径含 `/.thumbnails/` 的 MediaProvider 缩略图 fd 放行；原文件确定越界（pre==0）仍拒绝。
- **挂载自愈**：与 main.dex 独立；共享目录丢失时按事件修复，失败回滚，不改 SI 配置。
- **运行时开关**：系统属性 `persist.si_mount_fix.provider_guard`：
  - `1`（默认）：enforce（open/query/delete 均生效）；
  - `log`：open/query/delete 只记录不拒绝；
  - `0`：关闭 open guard 与 query/delete 过滤。
  - 注意：insert / update 的 placement 规则（`q0.g`/`q0.b`）不读取该开关，始终 fail-closed；`wt`/`rwt` open 在路径不可判定时仍会 open 前拒绝。

## 明确不覆盖 / 未验证

- SAF 用户主动授权的整树访问、`createWriteRequest` / trash；
- DownloadManager 真实下载内容落盘（只验证了 enqueue 与 provider 写入口）；
- 多用户、32 位进程、无媒体权限的负向组合；
- Android 15/16 真机全量 E2E（A17 真机为主，A15/16 为静态/harness）；
- `w` 模式的空文件创建副作用（见上）；
- `q0.b` 的合法 update 过度拦截（fail-closed，已知）。

## 已知限制（v2.2.5）

- **只适配分身用户 999**：`r.h` 按 `user == 999` 硬编码，与 daemon 侧的多开适配模型一致；其它 clone
  用户号、工作资料/多用户不生效（不做跨用户泛化，避免误放行）。
- **item URI 查询（按 `_id`）不经允许目录过滤（自 v2.2.3 起既有，非 v2.2.5 引入）**：允许目录的
  SQL 追加只作用于 collection URI；按 `_id` 查询 item URI 时，隔离应用可读到授权目录外媒体行的
  `_data`/`relative_path`/`_display_name` 等元数据。媒体**内容**读取仍受 open guard 保护：
  `openFile`/`openAssetFile`/`openTypedAssetFile` 的预检与 fd 复核照常拦截授权外文件。
- **`q0.h` 查询兜底仍按分身空间**：query/delete 对 `relative_path IS NULL` 的行用
  `_data LIKE '/storage/emulated/<user>/…'` 兜底；分身用户（999）按 `/storage/emulated/999/…`
  拼接，主空间 owner 行（`_data` 为 `/storage/emulated/0/…` 且 `relative_path IS NULL`）不在
  兜底范围，可能被查询过滤。设备实测 clone 媒体行的 `relative_path IS NULL` 为 0 条，**无实害
  样本**；既有行为，v2.2.5 未改 dex。
- **`q0$a` 的 query `_data` 重写使用硬编码用户前缀（既有）**：targetSdk<30 且配置了 observer/导出
  规则时，query 结果的 `_data` 重写按 `/storage/emulated/<user>/` 前缀匹配；分身用户（999）拿到
  的主空间行（`_data` 为 `/storage/emulated/0/…`）不会命中，因此不会被重写为配置的 source 路径。
  与上一条同族，属既有行为（非 v2.2.5 引入），不涉及文件内容读取。
- **`/mnt/pass_through/...` 未覆盖**：`r.f`/`r.h` 都没有该路径分支；若部分 ROM 的 MediaProvider fd
  走 pass_through 形态，guard 仍按原有未知/外置逻辑处理，**待真实样本**，本版未展开。
- **`r.d` 的 `r.h` 分支仅静态验证**：现有探针 `rd()` 固定 uid，没有覆盖 clone fd 路径；`r.c` 两处
  有合成 harness 证据（见“验证记录”），`r.d` 只做了静态审阅。
- **写入侧（`q0.g`）校验依赖应用可控字段，不等同读隔离（既有行为，未在 v2.2.5 变更）**：
  insert/bulkInsert/applyBatch/DownloadProvider 的写入判定使用应用提交的 `relative_path`/
  `volume_name` 等字段（SDK 35–37 不按 `/storage/emulated/<user>/` 判 `_data`；delete 复用 `q0.h`，
  受上面的 NULL 兜底限制）。该判定不能当作与读隔离等价的保证；本版未改写入侧，也不把写入隔离
  列为已对齐。

## 验证记录

### v2.2.5

- 合成 harness（GuardProbe，ART 反射调用 `r.h`/`r.c`/`r.d`）：clone 调用（uid 999）在 `_data` 为
  主空间 `/storage/emulated/0/DCIM/...`、允许 DCIM 时，precheck 由 0 变为 1；未授权目录仍为 0；
  user 0 的用例与 v2.2.4 基线一致。
- 部分 ROM 外部反馈：v2.2.5 测试版安装后媒体读取恢复且使用稳定（不点名机型/ROM）。
- **未覆盖**：本机真机分身应用（图库/选择器）端到端回归；`r.d` 的 clone fd 分支（见已知限制）。

### v2.2.3 基线（A17 真机）

- 7 个 query 面：0 行；
- `openFD` / `openInputStream` / `openAssetFD` / `openTypedFD`：全部拒绝；
- `MediaStore` insert：`null`；`bulkInsert`：0；`applyBatch`：`path rewrite failed`；
- 授权外的直接路径写：沙箱内成功、真实 `/data/media/0` 无文件；
- 自身/允许目录：读写正常；
- 最小探针：`probe/DCIMGrid.apk`（读取 DCIM 与写 Hello World）。

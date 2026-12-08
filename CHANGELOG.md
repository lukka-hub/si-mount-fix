# 更新日志

## v2.2.4（versionCode 2240）

适用范围：上一公开发布版为 v2.2.3。本版新增默认关闭的实验性功能，`main.dex` 与默认行为不变。

### 新增（实验性，默认关闭）

- **为多开/分身应用提供隔离支持**：WebUI 右上角「实验性功能」面板新增开关，默认关闭；不开启时行为与旧版一致。
  - 适用：部分 ROM 的多开/分身应用运行在独立用户下（当前适配分身用户 999），但进程看到的存储根仍是机主空间；SI 默认按 uid 推算用户号，把沙箱挂到 `/storage/emulated/<用户>`，分身进程读不到，隔离不生效。
  - 开启后：让分身用户出现在 SI 应用列表里，并把分身用户的挂载目标用户号映射为 0（挂到 `/storage/emulated/0`），源仍是分身自己的存储；机主用户行为不变。
  - 做法：只对当前适配的 SI 核心文件做极少量字节修改——server dex 改 1 个字节并同步 dex 头部 checksum/signature；daemon 加一条“仅分身用户映射 0”的条件分支（复用 BIND_NOW 下不可达的 PLT0 入口前 16 字节作为代码洞）。先备份（目录 700 / 文件 600）、对实际改写的文件置 `chattr +i`、重启 SI 生效；关闭时还原原文件并重启 SI。
  - 版本门禁（严格）：Android 15/16/17；增强模块 v29.0.1（versionCode 89）；只认已适配的 SI 版本 355，且服务端/守护文件大小与 sha256 精确匹配；用户门禁优先用 `pm list users`（较新系统的 `userlist.xml` 为二进制格式，不能当文本解析；文本 XML 与 `cmd user list` 兜底），除机主与分身用户外有其它用户即拒绝。读不到用户列表时 fail-open，但 `MULTIAPP_USERS=unknown` 可观测。任一不符即拒绝开启、不修改任何文件；SI 升级/文件未知时 `MULTIAPP_STATE=unsupported`，开机自动关闭并尽量反向还原旧版本补丁文件。
  - 实验性边界：仅覆盖已适配的 SI 版本（355）与分身场景，SI/系统/增强模块升级后需模块跟进；不改 SI 配置、不改 `main.dex`、不联网。开启/关闭会重启 SI，隔离短暂中断。
- **子命令与输出**：`check` / `status` / `apply` / `restore [--force]` / `disable [--force]` / `ensure [--boot]`；`check` 输出 10 个 `KEY=VALUE`（含新增 `MULTIAPP_USERS`，如 `0,999`）；`apply`/`restore`/`disable` 结束后先输出 `MULTIAPP_RESULT=ok|fail|busy`，再输出完整状态键（失败路径同样完整）。`MULTIAPP_STATE` 只有 off/on/partial/unsupported，`unknown` 仅为面板在脚本缺失/旧模块时的降级显示。
- **开机自动对齐**：`service.sh` 开机后台执行 `ensure --boot`，先等 `sys.boot_completed`（最多约 120 秒）再动作；文件被 SI 覆盖或运行中的 SI 仍是旧文件时重新对齐；门禁不再满足（SI 升级、出现其它用户等）时自动关闭：按 sha 扫描任意版本文件名的已知补丁并反向还原、删除开关记录；还原不完整时保留开关记录与备份并在 `multiapp.log` 提示。
- **卸载前自动还原**：`uninstall.sh` 先用 `check` 判定是否需要还原，再执行 `disable --force`；失败时保留 `multiapp-backup` 并打印恢复命令，不再删除备份。
- **还原语义**：`restore --force` 与普通 `restore` 有真实差异——普通 `restore` 遇到当前版本文件未知会拒绝，`--force` 才用备份整份恢复。面板「重新检查」只刷新状态，不会重新打补丁；需要重新对齐请重新开启开关或等开机 `ensure`。

### 修复（灰度测试中）

- 多开支持：SDK 35/36 上不再给未改写的 SI 服务端文件置不可变位，避免关闭/卸载后残留 `+i`。
- 多开支持：`disable` 失败返回非 0，卸载流程可感知；SI 重启失败时面板提示重启手机。
- 多开支持：卸载判定兼容多行输出（`APPLIED` 不在首行也能触发还原）；`check` 输出不可用时保留原版备份。
- 多开支持：`apply` 遇“文件已补丁但运行态未加载”时先停止旧 SI 再重启；清理失败显式报错。

### 优化

- **WebUI 实验性功能面板改为可折叠条目**：展开卡片后默认只显示两个实验项（标题 + 状态），点开条目才展开说明、状态与操作，多开入口不再被长文案挤出首屏；标题精简为「companion 高占用」「多开/分身隔离」，完整说明在展开后展示。
- 折叠态反馈：条目收起时行内 pill 显示检查中/执行中/待确认，动作结束弹出结果 toast；收起条目会自动取消未确认的二次确认。
- 卡片摘要徽标改为聚合语义（异常优先，按实际数量显示「N 项待处理」「N 项已启用」「N 项不可用」），不再与行内 pill 文案重复；多开已开启/待对齐在收起态也能看到。
- 二次确认显示剩余秒数（对读屏隐藏，避免 role=alert 每秒重播），超时取消不再抢占页面焦点；partial 提示去重并补标点。
- 窄屏标题压缩后 320/360px 两个条目行高一致；浅色主题次要文字对比度提升（≥4.5:1），reduced-motion 覆盖条目箭头与开关动效。

### 兼容层

- `main.dex` 不变（101,308 B / `791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1`），本版不改兼容层。

### 升级

安装后重启手机。实验性功能默认关闭，按需在 WebUI 右上角「实验性功能」面板开启/关闭；
命令行：`sh scripts/si-multiapp.sh check|apply|restore [--force]|disable [--force]|ensure`。

## v2.2.3（versionCode 2230）

适用范围：上一公开发布版为 v2.2.2。

### 修复

- **部分 ROM 上隔离应用读取“指定文件夹”空白**
  - SD 卡/UUID 外置卷：`r.f()` 归一化 `/sdcard`、`/mnt/media_rw/<卷>`、`/mnt/runtime/...`、`/mnt/user/<user>/<卷>`；`r.d()` 对外置卷 fd 放行，交由 SI namespace 管辖，不再一律拒绝。
  - `_data` 预检先归一化（`/data/media/0`、`/storage/self/primary`、`/sdcard`、`/mnt/user/...`）；无法判定返回“未知”，不再 open 前误拒。
  - 预检补本包 `Android/media` 例外（复用 `r.g()`）。
  - query 允许集补齐 `e/f/g/h`；`relative_path` 为 NULL 的旧行按 `_data` 回退，修复“列表 0 行”。
  - `owner_package_name` 命中调用包的条目（含 pending）直接放行。
  - 缩略图缓存豁免放宽为 `pre != 0`（原文件确定越界仍拒绝）。
  - `q0.k()` UUID 卷名判断修正（长度≥8 且含 `-`），UUID 卷重新纳入预检/query 覆盖。
  - 外置卷 `_data` 预检改为“未知交 fd 复核”（原实现返回 0 直接拒，SD/UUID 公共媒体仍空白），并保留 `/file/<id>` fallback（item 外置 + file 授权目录不再误杀）；
    外置卷 fd 只在预检未知或 owner 命中时放行，避免 r.c=1 与 fd 外置不一致时放宽。
  - `q0.d`/`q0.e`：`guard=0` 不再注入 query/delete 过滤；`guard=log` 只记录不真实过滤。
  - fd/_data 路径含 `/../` 的兜底拒绝（防路径穿越）。
- **部分 ROM 上读取媒体时发热**
  - `r.d()` 的 `Log.v` 前加 `Log.isLoggable`；`config==null` 提前返回，降低每次 open 的 readlink/拼串/日志开销。
- **部分 ROM 上开机后需手动“重新守护”**
  - service.sh：等待 eventd 20 秒（旧 6 秒会误报 `launch_failed`）；改为检查 supervisor 存活；supervisor/eventd 的 stderr 写入 daemon.log；`launch_failed` 只在 supervisor 与 eventd 都不在时写，并安排一次约 25 秒的后台自动重试。
  - 陈旧锁：pid 存活但 cmdline/boot_id 不匹配时按陈旧锁处理，不再“假成功”。
  - supervisor：3 秒检测粒度、eventd 退出后 5 秒重启；连续短命退出按 5/10/20/30 秒退避。
  - `fix-si-mounts.sh`：`dev_of_path` 返回未知时 bind 前 fail-closed；rollback 失败写 failed 并进入 180 秒退避，避免重复 bind/umount。
  - `si-mount-eventd.sh`：`boot_wait` 期间检测 `sys.boot_completed` 与存储可读后立即修复；启动时把 ns/SELinux/FUSE/boot 诊断写入 daemon.log。
- **工具/文档**
  - `tools/si-diag.sh` 纳入版本控制；诊断脚本补定制 ROM 的 MediaProvider 包名 `com.samsung.android.providers.media` 等。
  - `docs/main-dex-capabilities.md` 同步真实行为（外置卷、owner/pending、缩略图、guard 开关边界）。

### 兼容层
- `main.dex` 更新为 `101,308 B / 791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1`（v2.2.2 为 `100,172 B / 55703d620c3deab81122651289ce77730aebda9464a75d501df0069f044d108c`）；旧版可原地升级，识别 v2.2.2 为 `patched-legacy`。

### 升级
安装后重启手机。兼容性检测与旧版 dex 升级逻辑不变。

## v2.2.2（versionCode 2220）

适用范围：上一公开发布版为 v2.2.0；v2.2.1 为内部测试版，未公开发布，其变更已并入本版。

### 修复

- FUSE 重挂后沙箱重建失败：修正 dev_t 解码（`0:300` 曾被误算为 `4096:44`），消除 180 秒重试与“沙箱丢失”提示。
- Android 17 / HyperOS 4 上隔离应用读取相册、DCIM 被 provider guard 误拒。
- 面板与 WebUI 红字误报：修正允许目录与沙箱目录的设备号比较。
- Android/data、Android/media 混合挂载层误判。

### 优化

- 沙箱状态分级：同源叠层、回滚残留、真僵死；事件按 `kind|pkg|pid|uid|ns` 去重。
- 重建自愈：自动重建；与 SI 并发挂载时自动和解；无法自愈时提示重启应用。
- 兼容层 `main.dex` 更新至 `100,172 B / 55703d620c3deab81122651289ce77730aebda9464a75d501df0069f044d108c`（v2.2.0 为 `99,840 B / 5e342a662f9e553ee7ce4dd666cac3de46b2cb08f86d25d0f768e7df7e8d4b51`），旧版 dex 可原地升级。

### 升级

安装后重启手机。兼容性检测与旧版 dex 升级逻辑不变，详见 [version-compat.md](docs/version-compat.md)。

## v2.2.0（versionCode 2200）

- 兼容性 `main.dex` 更新为 `99,840 B / 5e342a662f9e553ee7ce4dd666cac3de46b2cb08f86d25d0f768e7df7e8d4b51`，仍是一份 dex 通配 Android 15/16/17。
- 修复 L1 provider open guard：`i<=0` 前置拒绝、`_data` 列判断、`/mnt/user` 归一化、URI 段数边界；`wt/rwt` 模式在 open 前拒绝，避免先截断后被 fd 复检拒绝。
- 修正 `size==9` 启动诊断日志方向：只有反射不完整（size!=9）才告警。
- 保留 `q0.b` 的 fail-closed update placement 过度拦截，不在本版放开（安全侧偏严，见 README 已知限制）。
- 识别并升级旧兼容补丁：v2.1 通用版 `92,856 / 2f3ca326…`、中间版 `99,804 / f7ffc4b5…` 显示 `patched-legacy`，可备份后升级到 v2.2 dex。
- 新增 [main-dex-capabilities.md](docs/main-dex-capabilities.md)，列明读写拦截、保留能力和未覆盖项。
- 新增最小探针 [probe/DCIMGrid.apk](probe/DCIMGrid.apk)（源码与说明在 `probe/`）。
- 「恢复原版」仍恢复到官方 `90,740 / a407674b…`；升级前旧 dex 备份为 `main.dex.legacy.*`，原版备份保留。

---

## v2.1.0（versionCode 2100）

- 新增「实验性功能」入口（右上角，默认关闭）：尝试解决 `zn-zygisk-companion` 偶发高 CPU。
  仅对增强模块 v29.0.1 / versionCode 89 生效，其它版本不改动。
- WebUI：状态 pill 移到版本行末尾；实验性入口固定在右上角。
- 技术说明见 [docs/companion-cpu.md](docs/companion-cpu.md)。

---

## v2.0.1（versionCode 2010）

WebUI 交互与首屏体验更新，不改变 dex、补丁流程与守护逻辑。

### 首屏与状态

- **首屏乐观模式**：打开页面先按「读取中」呈现快照/骨架，探测桥接期间不显示错误或未连接
  banner；最短宽限 1.2 秒，探针仍在跑时最多等 10 秒，超时先提示后台重试，连上后自动恢复实时。
- **状态读取失败不再闪红**：首次失败静默重试一次，错误延迟 1.2 秒上屏并保留上次数据；
  恢复成功后自动清除。
- **banner 去重与排序**：内容未变不重写 DOM，减少 `aria-live` 重复播报；多条提示按
  bad → warn → info 排列。实时 toast 与常驻 banner 分离，短提示不再覆盖警告。

### 兼容性检测卡片

- 改为默认折叠的 `<details>` 卡片，摘要显示「兼容性检测」和当前 dex 状态（已注入绿色、
  未注入黄色、读取失败红色）；状态刷新不会自动展开，只有用户执行动作时才展开。
- 展开后第一屏直接显示 6 条能力（`#patchCaps`），检测详情沉底；`no-target` /
  `unsupported` / `unknown` / 读取失败时不显示能力清单，只显示安装或状态说明。
- 未装兼容插件时摘要文案为「未装兼容插件」，展开仅提示安装/启用。

### 日志与布局

- 日志卡默认折叠，展开时才加载，关闭时只标记「有更新」；保留「重新加载」按钮与加载中反馈。
- 卡片顺序调整为：状态 → 兼容性检测 → 操作 → 配置 → 应用与可访问目录 → 日志 → 诊断。
- 日志长行改用 `overflow-wrap:anywhere`，不再把 `fixed=0` 之类的词拆开。
- 移动端 320px 操作按钮单列，小按钮点按高度 34px；补齐焦点样式与 `role`/`aria-live`；
  暗色模式颜色保持一致。无 root / 无桥接时隐藏不可用的空白配置表单。

---

## v2.0（versionCode 2000）

兼容性检测使用一份 `main.dex`（92,856 B / sha256
`2f3ca3263225d2577ab132e16dcc7273a61a80feea232b2f32e0100f6b3c8a22`）通配
Android 15/16/17，运行时按系统能力探测，不按 SDK 拆资产；用户确认后替换
`zygisk-storage-isolation/main.dex`，重启手机生效。

### 版本号

- `v2.0` 按 `major*1000 + minor*100` 编码为 `versionCode=2000`，高于此前已发布版本的编码，
  Magisk 能识别为更新。
- 不采用 `1.60`/`160`：把两段版本压成三位编码会低于已发布版本，Magisk 会判定为回退，
  模块页不会显示更新。
- `module.prop`、`update.json`、README/CHANGELOG、`tools/build.sh` 与 CI 的 tag 规则
  统一为 `v2.0` / `2000`；发布 tag 使用 `v2.0`。

### 新增能力

- **兼容性检测**：覆盖 Android 15–17（SDK 35/36/37）的应用列表、MediaProvider 导出、
  applyBatch、DownloadProvider 和 ServiceManager。
- **单份 main.dex**：只替换 `zygisk-storage-isolation/main.dex`，重启生效；自动备份、
  校验、失败回滚，不重启 SI server、不改 `configuration.json`。
- **运行时能力探测**：a1/a2 按 `getInstalledPackages` 的实际返回对象适配；u0 只在
  系统真的调用到某个方法名时处理；u2 用反射尝试 `ServiceWithMetadata`/`Service.binder`；
  类/方法缺失时回原路径或空跑。
- **具体能力清单**：WebUI「兼容性检测（main.dex）」卡片新增 `#patchCaps` 区块，
  按 SDK 35/36/37 分别列出 6 条可恢复能力；`CAPS` 继续作为 `check` 的一行摘要。
- **状态颜色**：未注入/旧补丁格式/`unknown`/`no-target`/`unsupported` 为黄色并解释原因；
  `patched` 为绿色（即使模块版本不匹配也表示 dex 已注入，动作置灰）；检查/读取/动作
  失败为红色。

### 恢复功能

- **应用列表**：Android 17 的 `PackageInfoList` 经 a1/a2 转为 `List`，修复 SI 空列表；
  Android 15/16 继续兼容旧 `ParceledListSlice`，列表读取不受影响。
- **MediaProvider 导出规则**：accessible 目录和 observer 的 source→target 规则在
  insert/update 中生效；`relative_path` 越界拒绝或改写；只有 `_data` 的 update
  fail-closed。
- **applyBatch（仅 MediaProvider/DownloadProvider）**：批量 insert/update 逐 op 改写，已导出的文件不会再被批量 update
  移回源目录；带 back-reference 的整批拒绝，不静默放行。
- **DownloadProvider**：`v.f` 规范化 hint、拒绝 `..`、target 幂等；`v.d` 对
  `/my_downloads` 和 `/my_downloads/<id>` 前缀匹配；批量 insert 逐 op 走同一规则。
- **ServiceManager**：Android 15 release 不启用不存在的 `getService2`，QPR1/QPR2 按
  实际 `Service` union 适配；Android 16 按 `ServiceWithMetadata`/`checkService2`
  形态适配；Android 17 `getService2`/`checkService2` 返回 `Service`、`checkService`
  为 `IBinder`；只 hook `activity`/`vold`，同 binder 返回原对象。

### 升级与回滚

- 检测到 88,336 B /
  `5413a01b6c49f360f3851af60be8820fcb8a4595d0c15697fcebac88b6d73891` 的补丁 dex
  时显示为 `patched-legacy`；Apply 先把它备份为 `main.dex.legacy.<时间戳>`，再写通用
  dex，原版备份保留。
- 原版备份为 `patch-backup/main.dex.<时间戳>`（600）；`restore` 只认 sha256 为
  `a407674b…`（90,740 B）的备份。
- apply/restore 失败回滚；`unknown` 且有有效原版备份时用 `restore --force`；模块
  版本不匹配时拒绝 apply/restore/force。
- 上游覆盖后重新 `check`；状态变成 `unknown` 时不要用旧的原版备份强恢复；卸载不自动
  恢复 `main.dex`，保留 `patch-backup`。

### 测试与限制

- A15/A17 模拟器 `dex2oat` 0 个 verification error、115/115 类加载；harness 58/58；
  baksmali→assemble 往返 byte-identical；禁止直接引用扫描 0。
- 未验证：A16、A15 QPR1/QPR2、真机、真机冷启动；真实 `IPackageManager`/PMS、真实
  MediaProvider/DownloadProvider E2E、`applyBatch` 的真实 `onTransact`、`q0.b` 跨 uid
  update、Download E2E。
- 不包含 `server-v355.dex`：SI daemon 每次启动（含开机）会把内嵌原版写回 server dex，
  替换不持久；A17-only 的 03 直接引用 `PackageInfoList`，不是 A15–A17 通用资产，也没有
  归档真机证据。

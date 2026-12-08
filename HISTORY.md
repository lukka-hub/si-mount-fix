# 演化过程（1.0 → 2.2.5）

> 说明：1.0~1.3.1 的提交是根据早期文档与发布产物回溯的说明，原始源码没有保留；
> 1.3.2 起是真实代码提交。1.3.3 未形成单独的发布 tag，1.3.4 接续。
> 2.0~2.2 的版本说明以 [CHANGELOG.md](CHANGELOG.md) 为准（v2.2.1 是内部测试版、未公开发布，
> 不单独列为用户可安装版本）；本文件从 v2.2.2 起按版本补记演化记录，v2.2.5 见末尾。

## 1.0 第一代：纯脚本补挂载

- 发现 SI 在应用 mount namespace 里只保留沙箱 bind；
- `fix-si-mounts.sh` 扫描 `/proc/*/mountinfo`，按需补齐共享目录。

## 1.1 修正来源层：f2fs 裸盘 → FUSE

- 补出来的挂载设备号是 `254:37`（f2fs），SELinux 不允许 untrusted_app 读；
- 来源改为 `/mnt/user/0/emulated/0/...`；
- 新增层校验：目标设备号必须等于沙箱设备号，否则拆掉重挂。

## 1.2 事件驱动 + 扫描提速

- `si-mount-eventd.sh`：kprobe(path_mount/path_umount) + 单独的 trace 实例 +
  `trace_pipe` 阻塞读；
- 内核 filter 排除 nsenter/magiskd，防止部分自触发；mount/umount 自身的事件靠事件 drain 吸收（1.4.0 起 filter 再补这两类）；
- 先按授权包名筛候选进程，扫描从 7.5s 降到约 0.23s；
- 保留 watchdog 轮询作为备选。

## 1.3 工程化

- 授权只来自 `configuration.json`；
- 沙箱识别必须形如 `/<user>/Android/data/<pkg>/sdcard`；
- 只处理存活 ≥15s 的进程；
- 重挂前循环拆干净，挂后校验设备号/条数，失败回滚；
- 单实例锁；多用户按 uid 取 FUSE 源。

## 1.3.1 第一个可刷入产物

- 打包为 Magisk 模块：`module.prop`、`action.sh`、`webroot/` 面板等；
- 作为后续代码基线的前身。

## 1.3.2 基线修复

- 面板全空/守护自杀问题修复；
- 成为当前 Git 代码历史的起点。

## 1.3.4 身份/开机/事件通道

- 身份校验、开机 FUSE 等待、`pipe_busy` 时不拆共享实例。

## 1.3.5 全扫提速 + 熔断 + 假活

- 单次 `ps | awk`、配置缓存、ms 级 churn、FUSE 等待、blind 检测。

## 1.3.6 FUSE defer

- 不再固定等 20 秒；fix 立即 `defer=fuse`，daemon 在开机宽限期退避重试；
- 区分 `boot_wait` / `fuse_missing`，修复事件风暴饿死重试。

## 1.3.7 修复 Magisk 体检

- action 环境 busybox `ps` 不支持 `-o uid`；固定系统 PATH/PS，体检不再误报 `error=ps`。

## 1.3.8 UI 减法

- 去掉重复的「运行模式」；「状态原因」→「状态上报」；
- 事件/自动模式隐藏轮询间隔；保留最小进程年龄。

## 1.3.9 发布定稿

- 发布文档、注释精简、作者署名；
- 同包多 PID churn 修复（CAND/BADK + fixed 去重）；
- 体检文案、reason 标签、FUSE/失败提示修正。

## 1.4.0 工程化收口

- **配置解析统一**：新增 `scripts/si-config.awk` 作为唯一解析实现，fix 与 list-apps 共用；
  压缩/多行 JSON、冒号逗号空白都支持，`packages` / `apps` 两种顶层字段都接受；
  fail-closed：显式 `enabled:false` 或非布尔值跳过，缺省保持启用（兼容旧配置）；
  未知模板、目录名含空格/`|`/引号等无法安全表示的一律跳过并打 `skipped=` 标签。
- **状态契约**：`status.json` 增加 `reason_text`（中文短标签，单一词表；带
  `+forced_event_unsupported` 后缀时先翻基础原因再追加后缀），只读快照增加
  `config{enabled,mode,interval,min_age}`；selftest/kprobe 失败改为 600 秒退避重试事件模式，
  poll 循环消费 `RETRY_AT` 的补扫时间，`young` 不再靠下一个事件触发。
- **daemon 边角**：kprobe filter 增加 `comm != mount/umount` 防自触发（自检期间先放宽、
  通过后才写最终 filter，否则自检会过滤掉自己的事件）；tracefs 恢复判据与启动一致（必须可写）；
  假活检测只在有真实流量时恢复；管道占用/重建路径的探测子进程及时回收。
- **打包**：版本号与包内文件白名单、可执行位等做前置校验，校验失败不产出半成品。
- **发布**：推送 `v*` tag 时校验版本一致并自动发布 Release。
- **测试与卸载**：修复脚本与守护之间的 RESULT 行格式收敛到一处，配置解析、状态优先级等
  补了用例；`uninstall.sh` 改为按 cmdline 精确匹配，不再宽泛 `pkill -f`。
- **WebUI / 操作**：状态展示统一走 `reason_text`，`churn`/`blind`/停用场景正确呈现；
  桥接失败会重置并回退只读快照（重新探测复用同一个 Promise，避免并发探测的旧结果把界面
  打回只读）；配置写入保留未知行并原子替换；补齐可访问性（`h1`、`aria-live`、
  `:focus-visible`、`aria-label`）。

## 1.4.1 沙箱丢失检测与重建

- **检测**：以前识别到过合法沙箱的包登记在 `.sandbox_seen`；这些包的进程在跑、年龄达标、
  配置里仍启用，但 `mountinfo` 里没有沙箱挂载时，判定为 `sandbox_gone`。
- **自愈**：非 dry 时把 FUSE 沙箱源 bind 回 `/storage/emulated/0`，校验设备号是当前 FUSE、
  条数为 1、source 指向该包沙箱后，再复用 `repair_one` 补 allow 目录与
  `Android/{data,media,obb}/<pkg>`；任何一步不满足就 `umount -l` 回滚。不杀进程、不改 SI 配置。
- **报告**：RESULT 增加 `sandbox=N`；重建失败或 dry-run 报 `skipped=sandbox_gone`，
  从未见过沙箱的包保持静默。`.fuse_dev` 记录本轮 FUSE 设备号供排障。
- **僵死区分**：沙箱本身是 FUSE、设备号不等于宿主 FUSE、且旧设备已不在宿主 mountinfo 时判为
  `sandbox_stale`，只提示重启应用，绝不 umount/bind；真正的层不同仍报 `skipped=layer`。
  可重建时若应用 ns 看不到 `/mnt/user/0/emulated`，当时会改用应用内
  `/storage/emulated/0/...` 作源（1.4.2 已删除该路径）。
- **安全边界**：宿主基准改用 `/proc/1/mountinfo` 的 `/mnt/user/0/emulated` 设备，
  逐进程比对应用 `/storage/emulated` 设备，分叉直接判 stale；`.sandbox_seen` 记录 `pkg|boot|ns|SB`，换 boot 后旧证据
  不再作为重建资格；重建子目录前先做层判定，别层挂载绝不 umount；共享目录源不可见时
  回滚刚 bind 的沙箱，不留下空沙箱。dry-run 不写任何状态文件。
- **配套**：新增 `tools/sandbox.test.sh`；`action.sh` / WebUI 增加沙箱丢失/僵死标签与体检文案；
  根因文档补充 vold 重挂 FUSE（MediaProvider 被杀）一节。

## 1.4.2 沙箱重建的安全边界与可观测性

- **回滚不叠父根**：只有沙箱 `umount` 确实卸干净才恢复被临时卸下的普通 FUSE 根；卸不干净时
  保留现状并报 `skipped=rollback`，不再把父根叠在残留沙箱上（避免应用看到整块存储）。
  回滚失败/原根恢复失败归为 `sandbox_stale`，不再混报可重试的 `sandbox_gone`。
  目标被别的挂载层占用时报 `sandbox_skip`（需重启应用），不再每 180 秒无效重试。
- **子进程**：`ps args` 为 `pkg:push` 时按基础包名 `pkg` 查配置、身份和 seen；
  `checked` 只统计配置里真实启用的进程；同包不同 namespace 分别处理。
- **dry-run 只读**：`-n` 不再清理/改写已有 `.sandbox_seen`（旧格式与空 ns 行只在非 `-n`
  持锁运行中清理）；沙箱退避键改用 `@sandbox`，避免和名为 sandbox 的自定义共享目录撞键。
- **日志去重**：同一份沙箱报告连续多轮只记一次日志，不再每轮刷重复行。
- **主扫描校验挂载栈**：`/storage/emulated/0` 必须“栈顶是本包沙箱且只有一层”才算健康；
  叠层/被其他层盖住时按 `rollback` / `sandbox_stale` 上报并提示重启应用，残留非本包沙箱
  不再登记为健康证据（K）。
- **失败退避**：复用 `.repairs` 的 failed 行做每包退避（180 秒，key 含 FUSE 设备号、boot、
  namespace），dev/boot/ns 任一变化立即失效；重建沙箱与 `repair_one` 的
  `source`/`source_ns`/`bindfail` 都不再每轮重试，RESULT 带 `retry=N`。
- **普通根 fail-closed**：没有本 boot、同 namespace 的 seen 证据时，普通 FUSE 根
  （root=`/` 或 `/0`）一律不卸不 bind，报 `sandbox_skip`（与可重试的 `sandbox_gone` 区分）；
  目标没有挂载（n=0）时仍可凭“源存在+属主匹配”重建。同 boot 异 namespace 回落同一条兜底规则，
  只有目标 n=0 才动手；本 boot 有任意 namespace 的行（或完全没有历史记录）即可回落，只有该包
  只剩旧 boot 行时才拒绝。
- **删除应用视图回退（ALT）**：应用 ns 看不到 `/mnt` 时直接失败，不再拿应用内
  `/storage/emulated/0/...` 当源；`sb_to_alt`/`sp_alt` 及相关用例一并移除。
- **状态与文案**：`status.json` 增加 `sandbox_rollback`/`sandbox_skip`，WebUI 主状态卡/banner、
  「操作」按钮直接显示这四项沙箱状态（最近一轮 fix 报错时标注为上次记录）。
- **action 健壮性**：体检加 `timeout 40`；拿不到 `RESULT` 行（空输出/前缀不对/超时/被 OOM）
  报“执行失败（无结果行）”，不再显示“没有需要修复”；fix 建锁失败改报 `error=datadir`。
- **发布**：用同一构建产物发布并校验资产 sha256（v1.4.2 资产前 8 位 `0201d2a2`）。
- **版本**：`v1.4.2` / `versionCode 142`。

## 1.4.3 边界收口

- **按原 root 恢复回滚**：卸普通 FUSE 根前记下 `(设备号, root)`；恢复时 root=`/` 用
  `/storage/emulated`，root=`/0` 优先从 FUSE 层 `/0` 挂回、应用 namespace 看不到时退回
  self-bind；恢复后必须“一层、设备号等于原值、root 等于原值”才打印已挂回，否则报
  `rollback`/`stale`。其它 root 不卸也不恢复。
- **裁剪不误删在跑的临时文件**：`--trim-only` 只清 PID 已退出或超过 30 分钟的
  `.si-out.dry.*` / `.si-conf.*` / `.si-parsed.*` / `.conf.cache.tmp.*`，活 PID 的新文件保留。
- **锚点目录缺失上报**：主扫描与重建循环里 `-d` 失败不再静默跳过，报
  `skipped=target_missing`、计入 `broken`，日志写出缺失的路径。
- **本次修复跟随当前轮**：守护每轮成功扫描都把 `last_fixed` 更新为本轮 `fixed`（0 也归零），
  累计值仍放在 `total_fixed`。
- **退避与 glob**：`.repairs` 的退避改看 `/proc/uptime` 单调时间，系统时间跳变不影响；
  旧格式（只写墙钟）的失败行按无退避处理，`retry=` 仍是剩余秒数。重建沙箱遍历
  `rb_allow` 时关闭 glob 展开，自定义目录名里的 `*` 按字面量补挂。
- **PID/ns 时点校验**：扫描时记录 pid 的 starttime（`/proc/<pid>/stat` 第 22 字段）、uid 与
  mount namespace，bind/umount 前重读比对，不一致报 `skipped=pid_changed` 且不碰挂载；
  扫描与动手之间的极短窗口保留在文档里说明。
- **版本**：`v1.4.3` / `versionCode 143`。

## 1.5.0 Android 17 应用列表可选补丁

- **问题**：Android 17（SDK 37）上 SI 8.8.1 r3684（server-v355）的应用列表为空，
  根因是 AIDL 返回类型 `PackageInfoList` 变更；替换 `server-v355.dex` 后列表恢复。
- **补丁脚本**：新增 `scripts/si-patch.sh`（`check` / `apply` / `restore` / `status`）。
  只替换 `/data/adb/storage-isolation/bin/server-v355.dex`，不碰 `main.dex`、
  不改 SI 配置、不动 SI 的其它文件，也不自动重启 SI。
- **安全边界**：`apply` 在 SDK 37、路径存在、SI versionName 前缀匹配且哈希为原版时执行；
  先备份原版（600），再复制到目标目录里的临时文件，`chown root:root`、`chmod 600`、
  校验 sha256 后原子替换；替换后再次校验目标 sha256，不符就用备份覆盖回去并报错。
  `unknown` 哈希拒绝操作，`patched` 重复执行是 no-op；锁防并发，持锁后会重新读状态。
- **恢复**：`restore` 从新到旧扫描备份，选第一份哈希为原版的；最新备份坏了会跳过。
  当前是 `unknown` 但存在有效原版备份时，加 `--force`（WebUI 为「强制恢复」）显式覆盖；
  恢复前会保存当前目标副本，失败时用副本回滚。
- **补丁资产**：`assets/server-v355.dex`；1.5.0 使用当时的补丁 dex，1.5.1 起改为自建 dex。
  构建时校验 sha256，zip 自检再校验一次，保持可复现。
- **界面**：WebUI 增加「Android 17 应用列表修复」卡片；首次检测到 `original` 时提示
  「应用补丁 / 暂不」，写 `.patch_prompted` 防重复，手动入口保留。应用、恢复、强制恢复
  都需二次确认，确认框显示目标 SI 版本和适用范围；`unknown` 且有有效备份时提供
  「强制恢复」；读取失败不隐藏卡片。结果回显并提示重开 SI；`action.sh` 增加一行补丁状态，
  不自动应用。
- **卸载**：卸载前若当前是补丁版，先尝试恢复原版；失败时保留数据目录（含备份）并打印路径，
  不再直接 `rm -rf` 唯一备份。
- **发布**：`v1.5.0` / `versionCode 150`，`update.json` 同步到 lukka-hub；管理器更新日志
  指向 `CHANGELOG.md`，只展示 1.5.0 的内容。
- **测试**：新增 `tools/patch.test.sh`，覆盖 SDK 不符、无 SI、版本门禁、原版应用、已应用
  no-op、unknown 拒绝、资产缺失/哈希不对、备份创建哈希、复制失败与替换后校验回滚、
  chown、umask 022 下 600、最新备份坏/旧备份有效、备份全坏、unknown 强制恢复、
  restore 当前副本回滚、无备份、持锁后重查、并发锁、卸载恢复/失败保留，以及 WebUI/action
  接线。

## 1.5.1 自建补丁 dex

- **鸣谢**：酷安用户「无所事事」提供了 Android 17 下 SI「无法读取应用列表」的解决思路。
- **自建 dex**：对官方 SI v355 的 `server-v355.dex` 自行反编译重打，不再使用 1.5.0 的补丁 dex；
  新文件 325,984 B，sha256 `7a941f35ee893f187f4b1c59995b43af0a1f9c12d3988dda0ea519d324c82bbe`。
- **反编译改动**：只改 4 条指令：
  1. `IPackageManager.getInstalledPackages(JI)` 返回类型 `ParceledListSlice` → `PackageInfoList`；
  2. `IPackageManager.getInstalledPackages(II)` 返回类型同上；
  3. 第一处 `ParceledListSlice.getList()` → `PackageInfoList.getList()`；
  4. 第二处 `ParceledListSlice.getList()` → `PackageInfoList.getList()`。
- **结构**：其余 386 类、1635 方法（1634 个方法体完全一致）、806 字段不变；新增字符串只有
  `Landroid/content/pm/PackageInfoList;`。
- **体积**：重打包时剥离了调试信息（不影响运行逻辑，只影响崩溃堆栈行号）；
  325,984 B，与原版 331,520 B 接近。
- **版本**：`v1.5.1` / `versionCode 151`；`CHANGELOG.md` 只展示 1.5.1。

## 1.5.2 SI server 自动重启与分级显示

- **自动重启 SI server**：apply/restore 成功后扫描 `/proc/*/maps`，只结束映射
  `server-v355.dex` 的进程（先 TERM 再 KILL），不杀 daemon/app；最多等 5 秒确认新进程
  出现并映射同一 dex。成功/未运行/失败分别写 `SERVER-RESTART ok/skip/fail` 日志；
  失败不回滚已写入的 dex，只提示重开 SI 或重启手机。
- **面板分级**：先只读 `getprop ro.build.version.sdk`，SDK 不是 37 时整张卡片隐藏且不请求
  `si-patch.sh check`；未装 SI（no-si）隐藏。SDK 37 但 `SI_MATCH=0` 或 `STATE=unknown`
  时显示卡片、按钮置灰并提示“当前 SI 版本/哈希不在支持范围，未做任何修改”；有有效原版
  备份且当前不是原版时只保留「强制恢复」。只有匹配的 `original` 才启用应用，`patched` 才启用恢复；
  首次提示也只在 SDK 37 + 匹配时出现。
- **测试**：新增 fake `/proc` + stub kill 的 server 重启成功/跳过/失败三条路径；补 SDK 14/15
  隐藏、版本不匹配置灰、unknown + 有效备份只留强制恢复的静态断言。
- **版本**：`v1.5.2` / `versionCode 152`；`CHANGELOG.md` 只展示 1.5.2。

## 1.5.3 失败可见性与重启加固

- **WebUI 补丁结果**：sync 桥接只回字符串、拿不到退出码，旧代码把它当成 errno=0，
  apply/restore 失败也会显示绿色“已应用/已恢复”。现在字符串结果标记为 errno 未知，
  动作结束后重新执行 `check`（已知 errno≠0 也先复核）：`STATE` 等于预期
  （apply→patched、restore→original）才继续判定；apply 还要求 `SERVER_PIDS>0`。
  输出含“自动重启失败/身份不符”降为警告，“无需重复操作”只作信息提示，读不到 STATE
  报“结果未知”；cb3/cb2 优先的探测顺序不变。
- **SERVER_PIDS**：`check` 输出映射该 dex 且排除明确其他应用后的进程数，面板据此避免“dex 写了但 server 没起来”
  也报成功。
- **跳过标签**：RESULT 会输出 `target_missing`（锚点/目标目录缺失）与
  `pid_changed`（扫描后进程变化），action 与 WebUI 补上中文标签；测试改为从 fix/awk
  自动抽取生产端 token，与两端标签双向比对，新增 token 漏标签会直接变红。
- **重启 SI server**：maps 路径与 `$DEX` 都用 `readlink -f` 归一化后比较，兼容符号链接、
  `/./` 和 ` (deleted)`，不再因子串命中误杀 `.bak/.orig`；身份正例放宽为 uid=0 或
  cmdline 含 `storage_isolation` / `storage-isolation`；没有 server 返回 2、身份不符返回 3
  并记录 PID；新进程只按 maps 识别，兼容非 root/无特征 cmdline，但排除 cmdline 明确带
  `com.`/`/data/app/` 等路径的其他应用；TERM 后、KILL 前复核，等待改为 0.1 秒计数、约 5 秒。
- **多 PID churn**：同包多个 PID 时 shell 会即时累加 churn，旧代码随后被 awk 的 Z 行
  扫描计数覆盖成 0；改为累加，`.churn` 行的写入/清理行为不变。第二个 PID 由失败退避
  挡住，不重复 bind。
- **@sandbox 撞键**：沙箱重建失败的退避键从 `@sandbox` 改为不可作目录名的 `/@sandbox`，
  合法的用户目录 `@sandbox` 恢复可用；配置缓存头从 `#SI2` 升到 `#SI3` 并带解析器+修复脚本指纹，
  旧缓存（可能仍写着旧目录列表）自动失效，避免升级后继续 bind 旧目录。
- **文档**：明确 1.5.0 旧补丁用户先 `restore --force` 再 `apply`，apply 遇到 unknown
  的报错也带同样提示。
- **测试**：补 `.bak` 不杀、模块 daemon 不杀、TERM 后 maps 变化不 KILL、` (deleted)`
  仍重启、符号链接 BIN、非 root/连字符 cmdline、非 root 新 server、两 PID churn 退避、
  `custom_dirs:["@sandbox"]` 合法目录与旧 `#SI2` 缓存失效，以及 WebUI 动作判定
  （node 实跑 STATE/SERVER_PIDS/输出文本组合）。
- **版本**：`v1.5.3` / `versionCode 153`；`CHANGELOG.md` 只展示 1.5.3。

## 1.5.4 补丁目标改为 main.dex

- **持久化根因**：SI 的 `daemon-v355` 每次启动（含开机）都会把内嵌原版写回
  `server-v355.dex`，补 server dex 每次开机必被还原。`zygisk-storage-isolation` 的
  `main.dex` 由 Zygisk 模块在开机时加载，替换后跨重启保持；真机重启验证 SI 列表仍为 31 个。
- **目标切换**：`si-patch.sh` 改为只替换
  `/data/adb/modules/zygisk-storage-isolation/main.dex`；原版 90,740 B，补丁 99,104 B。
  `module.prop` 新增 `siPatchModule` / `siPatchTarget`，版本门禁改为模块 v29.0.1/89。
- **去掉 server 逻辑**：删除 `/proc` 扫描、PID 识别、TERM/KILL 和 5 秒等待；`check` 只读文件
  哈希/大小，`apply`/`restore` 只做备份、原子替换与回滚，成功提示重启手机生效。
- **WebUI**：去掉 `SERVER_PIDS` 与动作后的二次 `check`，成功结果直接返回；卡片改为
  「Android 17 应用列表修复（main.dex）」，unknown 只提示/强制恢复。
- **卸载**：恢复目标同步改为 zygisk 模块的 `main.dex`。
- **版本**：`v1.5.4` / `versionCode 154`；`CHANGELOG.md` 只展示 1.5.4。

## 1.5.5 自建 main.dex 与 UI 异步化

- **自建 dex**：不再使用社区版 main.dex，改为对官方 main.dex 自行反编译重打：只改 4 条
  invoke（两个 `getInstalledPackages` 返回类型 + 两处 `getList` owner 改为 `PackageInfoList`），
  其余 112 类、446 方法、231 字段不变；剥离调试信息后 88,336 B / sha256 `5413a01b…`。
  原版 90,740 B / `a407…` 不变。与社区版指令级一致，仍建议先在目标机型抓 logcat 验证。
- **U1**：卸载不再自动恢复 main.dex；只要 `patch-backup/main.dex.*` 存在就只保留该目录并
  打印路径（即使 `BACKUP_OK=0`/sha256sum 不可用），其他数据照旧删除。
- **U2**：`restore`/`--force` 在模块版本不匹配时拒绝；WebUI「强制恢复」在 `!match` 时隐藏。
- **U3**：restore 成功卡片显示“已恢复原版，重启生效”；超时/无 errno 显示“结果未知，请刷新检查”；
  失败/超时不写缓存/不置 prompted，check 中动作按钮置灰；`loadPatch` 清旧结果；
  首次提示标记按目标+版本区分。
- **UI 异步**：check/fix/restart/config/apply/restore 改为后台执行 + 300ms 轮询；按钮独立 busy；
  check 8s / fix 30s / restart 10s 超时；补丁状态 30 秒缓存（过期后校验 mtime+size+sha）+
  手动「检查补丁」；动作后 `stat+sha256` 单次复核，不再全量 check。
- **版本**：`v1.5.5` / `versionCode 155`；`CHANGELOG.md` 只展示 1.5.5。

## 1.5.6 兼容社区旧补丁与按钮归一化

- **legacy 识别**：`check` 把 99,104 B / `6d4058bc…` 的社区版 main.dex 识别为
  `patched-legacy`，输出 `LEGACY=1`；未知版本才显示 unknown。
- **legacy 升级/恢复**：`apply` 从社区版升级时备份 `main.dex.legacy.<时间戳>`（600）后安装
  自建版，原版备份保留；`restore` 从社区版恢复只认有效原版备份，没有时提示
  “缺少原版备份，可先升级到自建版”。
- **UI**：`patched-legacy` 显示“旧版补丁”/“升级到自建版”/“恢复原版”；unknown 改“未知版本”，
  版本不匹配改“版本不匹配”。
- **按钮**：动作按钮统一 44px、min-width、padding、字号、圆角与 margin；主/次/危险层级清楚，
  检查补丁与耗时同排，badge 右对齐，窄屏可换行。
- **版本**：`v1.5.6` / `versionCode 156`；`CHANGELOG.md` 只展示 1.5.6。

## 1.5.7.1 待重启标记与按钮网格

- **按钮网格**：补丁卡片动作区复用「操作」卡片 `btn-grid` 2 列等宽网格，检查补丁也进网格；
  检查耗时移出按钮行，所有动作按钮统一 44px/圆角/字号/padding。
- **待重启标记**：apply/升级成功写 `patch-pending-reboot`（启动标识：boot_id，缺失时用
  当前时间减 `/proc/uptime` 秒数）；`check` 输出 `PENDING_REBOOT`，重启后标识变化自动删除标记；
  `restore` 删除标记。
- **UI**：黄色“重启手机生效”只在 `pendingReboot=1` 时显示；重启后不再出现。
- **版本**：`v1.5.7.1` / `versionCode 1571`；`CHANGELOG.md` 只展示 1.5.7.1。

## 1.5.8 微信 isolated 子进程与 seen 指纹

- **不是隔离对象**：微信按需拉起的 `com.tencent.mm:xweb_sandboxed_process_0…` 等 isolated
  子进程 uid 在 90000–99999，本来就没有 `/storage`。旧逻辑只按 `.sandbox_seen` 的
  `pkg|boot|ns` 匹配，ns inode 被内核回收复用后把它们当成主进程，`sandbox_pick(mode=1)`
  返回 `owner`，于是每轮写 `/@sandbox` 失败退避并在 daemon 里打一条“沙箱丢失”。1.5.8 在
  扫描阶段直接跳过 isolated uid（不计 checked/broken、不发 G、不写 seen/退避）；漏到重建
  路径时，只有 isolated uid 或本 boot 无 seen 证据的进程才报 `na` 跳过。有 seen 证据的普通
  应用即使 namespace 里没有存储根，也仍按真实丢失走重建/退避，避免把真实丢失误判成
  “无需重建”。普通应用 uid 10000–19999 不受影响。
- **seen 指纹**：`.sandbox_seen` 行改为 `pkg|boot|ns|uid|starttime|SB`，匹配键加入进程 uid
  与 `/proc/<pid>/stat` 第 22 字段 starttime；同一 ns inode 被不同进程复用时不再假命中。
  旧四段行按“无证据”处理，回落到“源存在 + 属主匹配”，真实丢失仍会重建。
- **日志**：gone/na 报告带 `pid`/`uid`/`ns`/`reason`；gone 都会写 180 秒退避，日志统一标
  “下一轮重试”，na（isolated/无 storage，不写退避）标“跳过”。daemon 按 pkg/pid/uid/ns
  去重，退避内不重复刷；每轮用“本轮仍存在的事件”重建签名表，事件消失（应用自愈或进程
  退出）后自动清签名，下一次真丢会重新记一条。
- **版本**：`v1.5.8.1` / `versionCode 1581`；`CHANGELOG.md` 只展示 1.5.8.1。

## 2.2.2 沙箱重建解码与僵死分类修正

- **问题**：v2.2.1 上线后，用户侧“模块一直在报沙箱问题”实际是两件独立的事叠加。① **P0 回归**：
  v2.2.1 为“按 target 类型校验 expected 层”引入 `dev_of_path()`，用 `stat -c %d` 取设备号后
  按 `/256`、`%256` 拆成 major:minor；内核 stat 返回的是 16 位编码 dev_t
  （`major=(d>>8)&0xfff`、`minor=(d&0xff)|((d>>12)&0xfff00)`），minor≥256 时必错——本机
  FUSE 是 `0:300`（`stat %d`=1048620），旧实现算成 `4096:44`，于是 FUSE 重挂后“bind 成功
  但校验必失败”，每 180 秒回滚重试，`.repairs` 反复写 `failed`、日志持续报“沙箱丢失”，
  只能重启应用才恢复。该回归只在 FUSE minor≥256 的 boot 上暴露（0:211/0:290 碰巧正确），
  所以测试与自测都没抓住。② **分类问题**：主扫描发现 `/storage/emulated/0` 多层时原先一律
  写 `stale`，但其中“同源叠层”（每层 dev/root 都是本包沙箱，常见于 SI 与模块并发挂载、
  fork+exec 继承后再隔离、回滚残留）功能通常正常，却被打成「沙箱僵死（需重启应用）」；
  eventd 对 stale 又没有签名去重，报告内容一变就按进程数重放，进一步放大“频繁”的观感。
- **修复**：`dev_of_path()` 按内核编码正确解码（FUSE `0:300`、f2fs `254:37` 都对），重建校验
  恢复；主扫描输出每层 dev/root，同源叠层拆成 `sandbox_overlay`（日志「沙箱叠层…重启应用后
  清理」）、他源残留归 `rollback`（「沙箱回滚残留…需重启应用」），只有旧 FUSE 会话/栈顶不符
  才报 `stale`（「沙箱僵死」）；重建 bind 后 n>1 先撤掉本模块刚挂的顶层（最多 3 次），撤到
  一层本包沙箱就按成功继续，撤不干净才报 `rollback`（此前报 `stale`）；eventd 对
  `stale`/`rollback`/`overlay`/`skip` 按 `kind|pkg|pid|uid|ns` 去重并带 pid/uid/ns/reason；
  `.repairs` 的 failed 行补 `reason=`；`status.json` 新增 `sandbox_overlay`（0/1，
  不按故障展示）。
- **验证方式**：① 容器测试桩——补 dev 编码用例（`stat %d`=1048620 必须解出 `0:300`；f2fs
  65061 → `254:37`）、RS 同源叠层/他源残留分类与 eventd 签名去重用例，随
  `sh tools/run-tests.sh` 回归；② 真机——用交付的 [gray-test.sh](tools/gray-test.sh) 基础模式
  做只读核对（解码单测 + 干跑扫描 + 运行观察），`--full` 追加受控实验（kill MediaProvider
  触发 FUSE 重挂，观察重建自愈、不再反复写 `/@sandbox failed`；若失败退避挡住自愈，脚本会在
  退避到期后最多手动触发 2 次模块修复、每次观察约 30 秒）。
  真机（Android 17 测试设备，v2.2.2 安装并重启后，2026-12-07）已回填：基础灰测
  PASS=31/0/0（多次）；`--full` 在 14:19/14:49 两次重挂后观察到 `沙箱重建`（共 7 次），
  期间 9 条 `沙箱僵死 reason=old-fuse` 均落在 kill 重挂窗口、重启应用后清除，无伪僵死/回滚。
  注意：本机 user0 FUSE 设备的 minor 均 <256（0:235/0:150/0:226），真机重建成功验证的是
  重建链路与分类/日志；minor≥256 的解码分支由单测/fixture 与 user999（0:428）真实挂载交叉校验覆盖。
- **版本**：`v2.2.2` / `versionCode 2220`；`main.dex` 为 100,172 B / `55703d62…`
  （上一公开版 v2.2.0 为 99,840 B / `5e342a66…`；内部测试版 v2.2.1 首次更新）。
  旧 dex 显示 `patched-legacy`（旧版注入），可原地升级；对照见
  [docs/version-compat.md](docs/version-compat.md)。

## v2.2.3（versionCode 2230）：部分 ROM 读空白/发热与开机守护修复

- **问题**：用户反馈部分 ROM 上 v2.2.0 起“指定文件夹读取空白、读取都是空白”、手机发热；v2.1.0 正常。根因：v2.2.0 的 provider guard 允许目录匹配只小写 fd 路径、配置目录用原始大小写拼前缀，`DCIM/Download/Pictures` 等大写目录恒不匹配（v2.2.1/2.2.2 的 `q0.y()` 已修）；v2.2.2 仍保留 SD/UUID 外置卷误拒、`r.c` 预检不归一化、query 过滤 `relative_path=NULL` 误杀、owner/pending 缺失、缩略图仅 `pre==1` 豁免、`q0.k` UUID 判断写反（漏拦）等问题。发热是 guard 逐次 readlink/拼串/`Log.v` 与误拒重试的次生。② 开机后常需到 KSU WebUI 手动“重新守护”：service.sh 只等 6 秒写 `launch_failed`、supervisor stderr 丢 `/dev/null`、陈旧锁只看 pid、eventd 退出后 30 秒才重启。
- **修复（dex）**：`r.f` 归一化 `/sdcard`、`/mnt/media_rw`、`/mnt/runtime`、`/mnt/user/<卷>`；`r.d` 外置卷 fd 只在预检未知或 owner 命中时放行（round1 审阅 B1/B2 修正）、`pre==2` 放行、缩略图豁免 `pre!=0`、`Log.isLoggable` 门槛、`config==null` 早退；`r.c` 预检先归一化并补 own Android/media，非 emulated 外置卷改为“未知”并继续 `/file/<id>` fallback、最终交 fd 复核（原实现返回 0 直接拒，SD/UUID 公共媒体仍空白）；新增 `r.n` 查 `owner_package_name`（pending 行 owner 即调用包，同路径放行）；`q0.h` 允许集对齐 e/f/g/h 且 `relative_path IS NULL` 回退 `_data`；`q0.k` UUID 判断修正；`q0.d/q0.e` 修正 guard=0/log 语义；`q0.y` 拒绝路径 `/../`。
- **修复（脚本）**：service.sh 20 秒等待、supervisor 判活、stderr 落 daemon.log、双失败才写 `launch_failed` 并一次自动重试；陈旧锁按 pid cmdline + boot_id 判定；supervisor 3 秒检测/5 秒重启、短命退出退避；`dev_of_path` 未知时 bind 前 fail-closed；rollback 写 failed + 180 秒退避；`boot_wait` 检测 boot_completed/存储可读后立即修复；启动写 ns/SELinux/FUSE 诊断到 daemon.log。
- **验证方式**：① 静态：三套解码器（baksmali/androguard/jadx）+ 运行时 harness（ART DexClassLoader 反射调用 q0.k/r.f/q0.l/r.c/r.d/q0.h/r.n，含 SD/UUID 假卷、owner 行、缩略图 pre 矩阵；round1 复审后补 r.c 外置/fallback 与 r.d 外置 fd 的 e2e A/B）；② 构建：baksmali→smali 组装 115 类 101,308 B，回读逐指令一致、115/115 类加载；③ 多轮独立静态审阅（review r1/r1b/r2/r2b/r3/r3b，见 si-issue1/reports/）；④ A17 真机多轮（部分 ROM 测试设备 / Android 17 / SI v29.0.1）：最终包安装+连续 4 次重启开机守护均自动 `mode=event reason=ok` 无 `launch_failed`；SI 隔离应用仅授权 DCIM 时 DCIMGrid-fullprobe `open=60/60、direct=9/9、query=92/151`（撤销 DCIM 授权时为 0/0，证明 allow/deny 两侧）；guard=1/log/0 的 A/B 与 SI dex 注入回滚/升级链实测；灰测基础 PASS=33/WARN=0/FAIL=0。
- **版本**：`v2.2.3` / `versionCode 2230`；`main.dex` 101,308 B / `791d8433…`（v2.2.2 为 100,172 B / `55703d62…`，可原地升级）。

## v2.2.4（versionCode 2240）：实验性多开/分身隔离支持

- **问题**：部分 ROM 的多开/分身应用运行在独立用户下，但进程看到的存储根仍是机主空间
  （`/storage/emulated/0`）；SI 默认按 uid 推算用户号，把沙箱挂到 `/storage/emulated/<用户>`，
  分身进程读不到，隔离不生效。列表层则是较新系统移除了 `IUserManager` 的多参 `getUsers`，
  SI 服务端调用失败后只列出机主用户，分身应用不出现在 SI 应用列表里。
- **实现（实验性，默认关闭）**：WebUI「实验性功能」新增开关；只对当前适配的 SI 两个核心文件
  做极少量字节修改——server dex 改 1 个字节并同步头部 checksum/signature（仅 SDK 37），
  daemon 加一条“仅用户号 999 映射为 0”的条件分支（复用 BIND_NOW 下不可达的 PLT0 入口前
  16 字节作为代码洞）。先备份（目录 700 / 文件 600）、`chattr +i`、重启 SI 生效；关闭时还原
  并重启 SI。开机 `service.sh` 后台 `ensure`（先等 boot_completed，最多约 120 秒）自动对齐；
  `uninstall.sh` 先用 `check` 判定再执行 `disable --force`，失败保留 `multiapp-backup` 并打印
  恢复命令。
- **门禁（R1 审查后加固）**：Android 15/16/17；增强模块 v29.0.1（versionCode 89）；只认已适配的
  SI 版本 355，服务端/守护文件大小与 sha256 精确匹配；用户门禁优先 `pm list users`
  （较新系统 userlist.xml 为二进制；文本 XML 与 `cmd user list` 兜底），读不到时 fail-open 但以
  `MULTIAPP_USERS=unknown` 可观测。SI 升级/文件未知时 `MULTIAPP_STATE=unsupported`，开机
  自动关闭：按 sha 扫描任意版本文件名的已知补丁反向还原、删开关记录；还原不完整时保留记录与
  备份并在 `multiapp.log` 提示。`restore --force` 才允许用备份整份恢复未知版本文件。
- **验证方式**：R1 修复后真机只读复核——重启后模块 v2.2.4，`check` 为 `MULTIAPP_STATE=on /
  MULTIAPP_RUNTIME=current`、运行中 SI 守护的 exe 哈希为补丁版，分身与机主实例的 mountinfo/隔离行为
  符合预期，SI 启动日志无 fatal（见 [docs/multiapp.md](docs/multiapp.md) 第 8 节）；另有脚本
  回读 sha256、门禁拒绝、`disable`/`ensure` 与 10 键输出契约的单测覆盖。
- **版本**：`v2.2.4` / `versionCode 2240`；`main.dex` 不变（101,308 B / `791d8433…`），
  默认行为不变。

## v2.2.5（versionCode 2250）：分身用户 provider guard 路径归一化修复

- **问题**：部分 ROM 的多开/分身应用运行在独立用户下（当前适配分身用户 999）；分身进程里的
  MediaProvider 上报的 `_data`/fd 仍是机主空间路径 `/storage/emulated/0/...`，而 provider guard
  用 `/storage/emulated/<用户>/` 拼允许目录前缀判定，分身用户对授权目录恒不匹配，表现为系统图片/
  文件选择器、相册、缩略图读取已授权目录被误拒（guard=1 时误拒明显，guard=0 时正常）。按路径直读
  仍取决于 SI 的允许目录挂载源，本版不改挂载侧。
- **修复（dex）**：新增 `r.h(String,int)`：`user == 999` 且路径以 `/storage/emulated/0/` 开头时，
  改写为 `/storage/emulated/999/` + 剩余路径；调用点 `r.c` 两处（`_data` 经 `r.f` 归一化后）与
  `r.d` 一处（fd 路径复核前）。机主（user 0）及其它用户判定不变。dex 为 101,488 B /
  `5e45e38d9f847256ea505806ea5e4f2f920cba4551dec2ab74164266960d8ff9`；v2.2.4 的 101,308 B /
  `791d8433…` 识别为 `patched-legacy`，可先备份再原地升级。
- **已知限制**：只适配分身用户 999；`q0.h` 对 `relative_path IS NULL` 行的 `_data LIKE` 兜底仍按
  分身空间拼参数（设备实测该形态 0 条，无实害样本）；`/mnt/pass_through/` 未覆盖（待样本）；
  `r.d` 的归一化分支仅静态验证。
- **工程**：诊断脚本的 dex 版本标注修正；缺少原版备份时的升级/恢复提示改为可行路径；测试与发布
  一致性校验补强（版本/哈希动态派生、旧补丁升级链、灰测包身份）。
- **验证方式**：① 合成 harness（GuardProbe，设备 ART 反射调用 `r.h`/`r.c`/`r.d`）：clone uid 999
  在 `_data` 为主空间路径、允许 DCIM 时 precheck 从 0 变 1，未授权目录仍 0，user 0 与 v2.2.4 基线
  一致；② 部分 ROM 的外部反馈表明 v2.2.5 测试版使用稳定；③ 尚无本机真机分身应用端到端
  （图库/选择器）回归，交由灰测补齐。
- **版本**：`v2.2.5` / `versionCode 2250`；`main.dex` 101,488 B / `5e45e38d…`（上一公开版 v2.2.4
  为 101,308 B / `791d8433…`，可原地升级）。

## 兼容与边界

- Android 13~17、Magisk/KernelSU、FUSE 存储；
- 13~16 按 AOSP/toybox 源码核对，17 实机验证；
- 挂载自愈仅主用户；工作资料/多用户不支持；实验性多开/分身隔离只适配分身用户 999（默认关闭）；
  不恢复已删除数据。

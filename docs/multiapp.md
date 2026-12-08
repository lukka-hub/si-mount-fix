# 实验性功能：为多开/分身应用提供隔离支持

> 对应版本：v2.2.4 起的「实验性功能」入口（默认关闭）。
> v2.2.5 的 `main.dex` 分身路径归一化（媒体选择器/缩略图）是独立修复，见
> [main-dex-capabilities.md](main-dex-capabilities.md)。
> 作用对象：Storage Isolation（SI）的服务端 `server-v<版本>.dex` 与原生守护 `daemon-v<版本>`。
> 本文记录背景、根因、字节级补丁、门禁、自动对齐、验证与限制；日常使用说明见 [README](../README.md)。

## 1. 背景

部分 ROM 提供「多开/分身」能力：它把分身应用放进一个独立的 Android 用户（本模块当前适配
用户号 999），分身与机主共用应用数据，但各自有独立存储空间。SI 的增强模式按进程所属用户号
给应用建 namespace 并挂沙箱；如果分身用户不在 SI 的用户列表里，或者沙箱挂到分身进程看不到的
路径，就会出现两类现象：

- 分身应用不在 SI 的「应用列表」里，无法单独配置隔离；
- 即使配置了隔离，分身进程看到的 `/storage/emulated/0` 仍是机主真实存储（隔离不生效），
  直读写文件/媒体可能绕过隔离，或出现目录、文件不可见。

本功能是**实验性、默认关闭**的开关：开启时对 SI 的两个核心文件做极少量字节修改并重启 SI，
关闭时还原原文件并重启 SI。不改 SI 配置、不改 `main.dex`、不联网。

## 2. 两个根因

### 2.1 列表层：多参 getUsers 被移除，SI 列不出分身用户

- SI 服务端（server dex）枚举用户时调用 `IUserManager.getUsers(boolean, boolean, boolean)`；
- 较新系统上该多参重载已被移除，只剩单参 `getUsers(boolean)` / `getVisibleUsers()`；
- 调用抛 `NoSuchMethodError` 后被 catchall 吞掉，用户列表只剩机主用户 0，分身用户永远不会被
  枚举 → 分身应用不出现在 SI 应用列表里。
- 修复思路：把分支门槛字节改掉，强制走单参 `getUsers`；只在需要它的系统（SDK 37）上打补丁，
  更早系统保留原文件。

### 2.2 隔离层：SI 按 uid 推算用户号，沙箱挂到分身看不到的路径

- SI 守护拼挂载目标时，用进程 uid 推算“用户号”，把沙箱挂到 `/storage/emulated/<用户号>`；
- 分身进程的 uid 属于分身用户（999），但该进程看到的存储根仍是 `/storage/emulated/0`
  （机主空间），`/storage/emulated/999` 对它不可见；
- 结果：SI 把分身沙箱挂到分身看不到的路径，分身实际仍读写机主真实存储，隔离形同虚设。
- 修复思路：在“挂载目标用户号”的取值处加一条条件判断——只有用户号 999 时才改成 0，
  其它用户（含机主）保持原逻辑。

## 3. 补丁一：server dex（列表层）

- 目标文件：`/data/adb/storage-isolation/bin/server-v<版本>.dex`（当前适配版本 355）。
- 文件门禁：331,520 B；原版 sha256
  `c410e8924da1a08f8fe05d8e5d36cae5eb1cb6a192bca219f9b940471db08d7a`，补丁版 sha256
  `d8bfa302bf9a29f3fac63ceecc1c8c71c01b7a29d311610d0a37f4f5182c9abb`。
- 改动：
  - **内容 1 字节**：文件偏移 194,360（0x2F738）处 `0x1e`（30）→ `0xff`（255），
    把“多参 getUsers 分支”的门槛值改掉，使服务端走单参 `getUsers`；
  - **dex 头部同步**：偏移 8 起共 24 字节 = `checksum`（4 字节）+ `signature`（20 字节），
    按补丁后的内容重算写入，保持 dex 文件自洽（文件长度不变）。
- 生效范围：仅 SDK 37 写这个补丁；SDK 35/36 保留原文件（`MULTIAPP_SERVER=n/a`，门禁仍要求它是已知版本，见第 5 节）。
- 还原：内容字节与头部 24 字节写回原值，回读 sha256 必须等于原版哈希。

## 4. 补丁二：daemon（隔离层）

- 目标文件：`/data/adb/storage-isolation/bin/daemon-v<版本>`（当前适配版本 355）。
- 文件门禁：374,336 B；原版 sha256
  `ce07241dfd81e4e3617256574af65117c44d7966d24892623176397e2b9db206`，补丁版 sha256
  `4edcab473f737977503e1d218b462cb294860ffcee507176e7910481e2348c0d`。
- 改动两处（ARM64 指令级，共 20 字节）：

  1. 偏移 27828（0x6CB4）：原指令 `ldr w4, [sp, #0x20]`（`e4 23 40 b9`）改为 4 字节分支
     `b 0x9100`（`13 09 00 14`）；
  2. 代码洞偏移 37120（0x9100），16 字节：

     ```text
     ldr  w4, [sp, #0x20]     ; 恢复被覆盖的取值
     cmp  w4, #999            ; 用户号 == 999 ?
     csel w4, wzr, w4, eq     ; 是则置 0，否则保持原值
     b    0x6CB8              ; 回到原指令的下一条
     ```

- 代码洞来源：这 16 字节是 PLT0 入口的前 16 字节；二进制以 BIND_NOW 链接，没有 lazy 符号解析，
  这段 PLT0 前导不会被执行，因此可安全复用为代码洞（原 16 字节在还原时写回）。
- 用户号 999 是当前适配的多开实现的固定值；其它用户号不支持（见门禁与局限）。
- 还原：两处写回原字节，回读 sha256 必须等于原版哈希。

## 5. 门禁

`apply` 执行前逐项检查；任一项不满足即**拒绝开启，不修改任何文件**。开机 `ensure` 遇到门禁
不再满足时会自动关闭并尽量还原（见第 6 节）。

| 门禁 | 条件 | 不满足时 |
|---|---|---|
| 系统 | Android 15/16/17（SDK 35/36/37） | `MULTIAPP_STATE=unsupported`，开关不可用 |
| 增强模块 | `zygisk-storage-isolation/module.prop` 的 `version`/`versionCode` 等于本模块适配值（**v29.0.1 / 89**） | 拒绝开启，不改文件 |
| SI 版本 | `/data/adb/storage-isolation/.server_version` 存在且为已适配版本 **355** | 拒绝开启；`unsupported`；开机 `ensure` 自动关闭并尽量还原 |
| SI 文件 | 服务端/守护文件存在，且大小 + sha256 命中“原版或补丁版”；SDK 37 才会写服务端补丁（SDK 35/36 只校验内容、不写） | 拒绝开启；未知版本不会被备份或写入 |
| 用户组合 | 用户列表只有 0（机主）与 999（分身） | 拒绝开启；开机 `ensure` 自动关闭并还原 |

- 用户列表读取顺序：优先 `pm list users`（解析 `UserInfo{<id>:`），文本 XML
  （`userlist.xml`）兜底，再尝试 `cmd user list`。较新系统的 `userlist.xml` 是二进制 ABX
  格式，不能当文本解析。
- 两路都读不到时 fail-open（不在这一步拦截），但 `check` 会输出 `MULTIAPP_USERS=unknown`，
  让门禁是否真的生效可观测；不猜用户组合。
- 开启后 `check` 会同时报告补丁与运行态；文件被 SI 覆盖时状态为 `partial`，重新开启开关或
  开机 `ensure` 会重新对齐。面板「重新检查」只刷新状态，**不会**重新打补丁。

## 6. 状态、输出契约与开机自动对齐

- **命令行入口**：`sh scripts/si-multiapp.sh check|status|apply|restore [--force]|disable [--force]|ensure [--boot]`。
- **状态标记**：`/data/adb/si-mount-fix/multiapp.state`（开启成功才写，含 sdk/si/时间戳）。
- **输出契约**：`check` 恒退出 0，输出 10 个 `KEY=VALUE`：
  `MULTIAPP_STATE`（off/on/partial/unsupported）、`MULTIAPP_APPLIED`、`MULTIAPP_SDK`、
  `MULTIAPP_SI_VERSION`、`MULTIAPP_SERVER`、`MULTIAPP_DAEMON`、`MULTIAPP_RUNTIME`
  （current/stale/down/unknown）、`MULTIAPP_SERVER_PATCH_NEEDED`、`MULTIAPP_USERS`
  （如 `0,999`；`unknown` 表示读不到用户列表）、`MULTIAPP_MSG`。
  `apply`/`restore`/`disable` 动作结束统一先输出 `MULTIAPP_RESULT=ok|fail|busy`，再输出上述
  完整状态键（失败路径同样输出完整键；`disable` 被锁时只回报 `MULTIAPP_RESULT=busy`）。
  退出码：0 成功 / 1 失败 / 2 被锁或用法错误。
  `MULTIAPP_STATE` 不再产出 `unknown`；面板在脚本缺失/旧模块时才会用 `unknown` 作为降级显示，
  期间开关禁用。
- **运行态**：按 `/proc/<daemon pid>/exe` 的 sha256 判断当前运行的 SI 守护是否已是补丁版
  （`current` / `stale` / `down`，无法判断时为 `unknown`）。
- **开机自动对齐**：`service.sh` 开机后台执行 `ensure --boot`，先等 `sys.boot_completed`
  （最多约 120 秒）再动作，只写 `/data/adb/si-mount-fix/multiapp.log`，不阻塞开机：
  1. 没有开关记录但发现补丁残留 → 还原（默认关闭更安全）；
  2. 有记录但门禁不再满足（SI 升级到未适配版本、出现工作资料/其它用户等）→ 自动关闭：
     按 sha 扫描 `SI_BIN` 下任意版本文件名的已知补丁并反向还原，删除开关记录；还原不完整时
     保留记录与备份并在日志提示；
  3. 有记录且文件被 SI 覆盖（`partial`）或运行中的 SI 仍是旧文件（`stale`）→ 重新打补丁并重启 SI；
  4. 已是 `on` + `current` → 不做任何事（幂等）。
- **关闭 / 卸载**：`disable [--force]` 走还原流程但不要求门禁通过，供卸载使用；
  `uninstall.sh` 先用 `check` 判断是否存在补丁或开关记录，再执行 `disable --force`；
  失败时保留 `multiapp-backup` 并打印恢复命令，不删除备份。

## 7. 备份与还原

- **备份目录**：`/data/adb/si-mount-fix/multiapp-backup/`（目录 700、文件 600），文件为
  `server-v<版本>.dex.orig` / `daemon-v<版本>.orig`；只在当前是原版时备份，写入后校验 sha256，
  已有同内容备份不重复写。
- **还原顺序**：当前文件已是原版 → 跳过；是补丁版 → 按补丁字节反向写回；还原后回读 sha256
  必须等于原版。
- **未知版本（`restore --force`）**：当前文件大小/哈希不是已知原版或补丁版时，普通 `restore`
  拒绝；只有 `restore --force` 才用备份整份覆盖（备份必须与已知原版哈希一致）。`disable --force`
  用于卸载场景，同样可以走备份恢复未知文件。
- **不可变位**：只对**实际被改写的文件**置 `chattr +i`（SDK 37 为服务端与守护两个文件；
  SDK 35/36 只冻结守护，服务端保持原样、不置不可变位），避免 SI 启动流程重写；还原前先
  `chattr -i`，关闭/卸载成功后不会给 SI 原始文件留下不可变位。
  `chattr` 不可用时补丁仍会写入（best-effort），但可能被 SI 启动流程覆盖，开机 `ensure` 会重新对齐。
- **SI 重启**：先结束 `storage_isolation_daemon` / `storage_isolation`，再从
  `zygisk-storage-isolation` 模块目录用 `ZYGISK_ENABLED=true ./starter` 拉起并等待守护就绪，
  并校验运行中守护的 exe 哈希等于磁盘文件；失败时保留状态并提示重启手机。

## 8. 已验证证据

以下为机制验证阶段在测试设备（Android 17 / SDK 37，机主用户 0 + 分身用户 999）上的实测记录；
用户可见文案不写具体机型/ROM。

| 场景 | 观察 |
|---|---|
| 列表层 | server dex 1 字节补丁并重启 SI 后，SI 应用列表同时出现机主与分身用户两条同包条目，配置中两行均为 enabled |
| 隔离层 | daemon 补丁后，分身实例 `/storage/emulated/0` 的 mountinfo root 指向分身自己的沙箱（`/999/Android/data/<包>/sdcard`），不再是机主真实存储；SI native 日志出现 `/mnt/user/999/emulated/999/Android/data/<包>/sdcard -> /storage/emulated/0` |
| 写入落点 | 分身实例可在自己沙箱内创建/写入文件并读回；机主实例的挂载与写入落点无变化（隔离无回归） |
| 持久 | 对实际改写文件 `chattr +i` 后重启 SI，补丁保持；SI 启动流程尝试重写 server dex 被拒绝（日志软错误），SI 正常运行 |

脚本层面另有字节级约束：每次打补丁/还原后都回读 sha256，必须精确命中补丁版/原版哈希才继续，
不匹配会立即回滚或报错；门禁不满足时 `apply` 直接拒绝、不写文件。宿主机单测
`tools/multiapp.test.sh` 覆盖门禁拒绝、备份/补丁/还原与 `ensure` 四态。

### R1 修复后的真机复核（v2.2.4 记录，重启后只读）

v2.2.4 安装并重启后，在测试设备（Android 17 / SDK 37）上做了只读复核；R1 后端修复只涉及
脚本门禁/还原路径，未改动 SI 补丁字节：

- 模块 `module.prop` 为 v2.2.4 / versionCode 2240；`si-multiapp.sh check` 输出
  `MULTIAPP_STATE=on` / `MULTIAPP_APPLIED=1` / `MULTIAPP_SDK=37` / `MULTIAPP_SI_VERSION=355` /
  `MULTIAPP_SERVER=patched` / `MULTIAPP_DAEMON=patched` / `MULTIAPP_RUNTIME=current`，退出码 0；
  运行中的 `storage_isolation_daemon` 的 `/proc/<pid>/exe`
  sha256 与 daemon 补丁版一致。
- 启动分身实例后，其 `/storage/emulated/0` 的 mountinfo root 指向
  `/999/Android/data/<包>/sdcard`（源仍是分身自己的存储），不再是机主真实存储；机主（user 0）
  实例的挂载几何与隔离行为保持不变。
- SI 启动日志（`StorageRedirectNative` / `storage_isolation` 相关）未发现 fatal；本次复核为
  只读，未在复核中再次执行 apply/restore。

## 9. 局限

- **实验性**：只适配 SI 版本 355 与分身用户号 999；SI、系统或增强模块任一升级导致文件/接口
  变化后，功能会拒绝开启（`unsupported`）并在开机 `ensure` 时自动关闭、尽量还原，需等本模块
  跟进适配。
- 未覆盖工作资料/多用户；检测到其它用户会拒绝开启，并在开机 `ensure` 时自动关闭。
- 用户门禁读不到用户列表时 fail-open（不拦截），`check` 的 `MULTIAPP_USERS=unknown` 可观测；
  若需要严格拦截，请先确认设备上能读到用户列表。
- 不同 ROM 的多开实现（用户号、目录布局、多实例/多分身）未逐一验证；本功能只做“列表 + 挂载
  目标用户号映射”两处最小改动，不改变 SI 的其它隔离语义。
- 开启/关闭会重启 SI，期间隔离短暂中断；建议不在重要操作时切换。
- **媒体读取是独立修复**：v2.2.5 的 `main.dex` 对分身用户（999）的 provider guard 路径做归一化，
  修复媒体选择器/相册/缩略图读取已授权目录（见 [main-dex-capabilities.md](main-dex-capabilities.md)）；
  它不改 SI 的允许目录挂载源，按路径直读仍受挂载源限制。
- **挂载自愈只覆盖机主（user 0）进程**：模块自愈扫描只处理 user 0 进程，分身用户（999）进程的
  沙箱挂载不参与自愈；该限制与 README「注意事项与限制」的 user 0 声明一致，开启多开后仍然存在。
- `chattr` 不可用时补丁可能被 SI 启动流程覆盖，靠开机 `ensure` 重新对齐。
- 不改 SI 配置、不改 `main.dex`、不联网；不开启时默认行为与旧版一致。

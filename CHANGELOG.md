# 更新日志

## v2.2.2（versionCode 2220）

- 本版**包含未单独发版的 v2.2.1 变更**（兼容性 `main.dex` 更新、Android 17/HyperOS 4 DCIM 读取修复、WebUI 误报修复、层保护）；从 v2.2.0 升级等于跨两个小版本。
- 修复 FUSE 存储重挂后沙箱重建失败的 bug（设备号解码回归：`0:300` 被误算成 `4096:44`，导致每 180 秒重试并反复提示“沙箱丢失”）。
- 优化「沙箱僵死」提示：区分同源叠层（可忽略）/ 回滚残留 / 真僵死，并按事件去重，显著减少重复刷屏。
- 自愈与体验优化：重挂后能自动重建的沙箱直接恢复；与 SI 并发挂载可自动和解；无法自愈的真僵死明确提示“重启应用”。
- 兼容层 `main.dex` 相对 v2.2.1 **不变**（100,172 B / `55703d62…`，本版无需重新打补丁）；注意 **v2.2.1 已更新过 dex**（v2.2.0 的 99,840 B / `5e342a66…` → 100,172 B），旧 dex 会被识别为 `patched-legacy`（「旧版注入」）并按提示升级，逻辑与以往一致。版本/dex 对照见 [version-compat.md](docs/version-compat.md)。

## v2.2.1（versionCode 2210）

- 修复 Android 17/HyperOS 4 上 SI 隔离应用读取 DCIM 被 provider guard 误杀：`q0.l` 支持 `ModulePackageConfig.g` 的 `ArraySet<Pair>` 两侧、路径大小写不敏感、拒绝空/`/`/`..`/绝对路径/`Android`/`Android/data|obb`；`r.d` 在 `pre==1` 时对 `/.thumbnails/` fd 做受控豁免，避免 `loadThumbnail` 仍被拒。
- 修复 WebUI 红字误报：`list-apps` 普通允许目录按宿主 FUSE 0:211 比较，Android/data|obb 才按 sandbox f2fs 254:52；Android/media 按 FUSE。
- 修复 `fix-si-mounts` 层保护：接受 f2fs sandbox；`target_action` / `repair_one` 按 target 类型校验 expected 层（普通目录/Android media=FUSE，Android data/obb=sandbox）。
- 兼容性 `main.dex` 更新为 `100,172 B / 55703d620c3deab81122651289ce77730aebda9464a75d501df0069f044d108c`；仍是一份 dex 通配 Android 15/16/17。
- 历史说明：v2.2.0 的 99,840 / 5e342a66 保留在下方，便于回滚识别。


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

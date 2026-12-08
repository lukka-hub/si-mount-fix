# si-mount-fix v2.2.5 灰测说明

这份说明配合 `gray-test.sh` 使用：在真机上安装 v2.2.5 模块并重启后，跑一遍脚本确认基础功能在你的设备上生效，并把报告发回。分身应用的媒体读取与实验性多开支持都是**可选**的手工验证项（见下文）。

## 这次改了什么（灰测要盯什么）

1. **分身用户媒体读取修复（本版主要变更）**
   部分 ROM 的多开/分身应用运行在独立用户下（当前适配分身用户 999）；分身进程里的 MediaProvider 上报的 `_data`/fd 仍可能是机主空间路径 `/storage/emulated/0/...`，provider guard 旧版按 `/storage/emulated/<用户>/` 的允许目录判定会误拒，表现为系统图片/文件选择器、相册、缩略图读不到**已授权**目录。v2.2.5 起 `main.dex` 仅对 user 999 把该前缀归一化为 `/storage/emulated/999/...` 后再判定；未授权目录仍拒绝，机主（user 0）判定不变。
   范围限制：只修 provider guard 的判定路径，**不改 SI 的允许目录挂载源**——按路径直读仍受 SI 挂载源限制；只适配分身用户 999；`/mnt/pass_through` 未覆盖（待样本）；fd 复核侧（r.d）仅静态验证。**这不是分身隔离的完整修复。**
   灰测点（可选）：**分身应用里打开系统图片/文件选择器或相册，能看到并读取 SI 已授权目录（如 DCIM/Pictures/Download）中的图片与缩略图；未授权目录仍不可见；机主应用无回归。**
2. **兼容层 dex 更新**
   `main.dex` 更新为 101,488 B / `5e45e38d…`；v2.2.3/v2.2.4 的 101,308 B / `791d8433…` 在本版显示「旧版注入」，可先备份再原地升级。旧 dex 备份为 `main.dex.legacy.<时间戳>`，原版备份保留。
   灰测点：**面板/`check` 状态正确；旧版 dex 可点「升级到通用版」，重启手机后生效；没有原版备份时提示的是真实可行的路径。**
3. **诊断/提示/工程修复**
   诊断脚本对新旧 dex 的版本标注修正；版本/哈希断言、发布文档一致性、灰测包身份校验补强。灰测点：**`check` 正常返回、无异常退出；诊断输出里的 dex 版本标注与安装包一致。**
4. **v2.2.2/v2.2.3/v2.2.4 的修复保持有效**
   provider guard 的路径归一化/大小写（SD/UUID 外置卷、`/sdcard`、`/mnt/media_rw`、`/mnt/user/...`）、`_data` 预检、query 允许集与 `relative_path=NULL` 回退、读取媒体发热、开机守护、沙箱重建/僵死分类保持；v2.2.4 的实验性多开/分身隔离（默认关闭）、开机 `ensure`、卸载前自动还原也保持（本版未改多开门禁与 server/daemon 补丁字节；仅修复实验性多开 `restore` 在 SI 重启失败时误报 `ok`/rc0，现为 `fail`/rc1，并提示重启手机或手动启动 SI）。
   灰测点：**隔离应用能读取授权目录里的图片/视频，列表不为 0 行；未授权目录仍被拒。**

## 安装

1. 手机 root（Magisk / KernelSU 均可），已装 Storage Isolation（存储空间隔离）+ 本模块旧版本。
2. 用 Magisk/KernelSU 管理器**手动安装**本目录的 `si-mount-fix-v2.2.5.zip`，**重启手机**（脚本要等新版守护起来才是 v2.2.5）。
   > 灰测请手动安装交付目录里的 zip，**不要在模块更新检查里点更新**：v2.2.5 的 GitHub Release 尚在发布流程中，`update.json` 指向的资产在 Release 创建前会 404。
   >
   > `module.prop` 的描述以「（测试版）」开头，这是灰度版本的标记；公开发布前会移除或另行说明。
3. 确认模块已启用。

## 运行

```sh
# 基础灰测（只读，约 1-2 分钟）
su -c 'sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.5/gray-test.sh'

# 追加受控自愈实验（会 kill 掉 MediaProvider，系统会自动重启它；期间应用沙箱短暂失效）
su -c 'sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.5/gray-test.sh --full'

# 观察时长/无人值守
su -c 'sh .../gray-test.sh --watch 120 --full --no-confirm'
```

脚本会自己找同目录的 `gray-test-manifest.txt`（版本/哈希核对）、`si-mount-fix-v2.2.5.zip`（完整性核对）。
把整份报告目录的路径（脚本末尾会打印）压缩发回即可，通常是：

```
/sdcard/Download/DSH-Go/gray-test-<时间戳>/
```

## 可选一：分身应用媒体读取手工验证（本版主要变更）

> 仅当你的设备确实有「分身/多开」应用（SI 中能看到用户 999 的条目）且愿意验证时再做；不做也不影响基础灰测结论。开启多开隔离会重启 SI，隔离会短暂中断。

1. **准备**：在 SI 里给一个分身用户（user 999）的应用配置隔离，并至少授权一个目录（如 DCIM、Pictures 或 Download）。若 SI 应用列表里还看不到分身用户，先按「可选二」开启实验性多开/分身隔离再配置。
2. **读取验证**：在分身应用里打开系统图片/文件选择器或相册，进入已授权目录。
   期望：**能看到缩略图并成功读取/发送图片**（这是 v2.2.5 修复的路径）。
3. **负向验证**：在分身应用里尝试访问未授权目录。
   期望：**仍看不到内容或读取被拒**。
4. **机主回归**：在机主（user 0）应用里重复一次同样的读取。
   期望：**行为与安装 v2.2.4 时一致，无新增失败**。
5. 记录：设备/ROM、是否开启实验性多开、授权的目录、成功/失败现象；失败时附 `si-diag.sh` 输出与截图。
   注意：按路径直读（不经 MediaProvider）仍受 SI 挂载源限制，这一项**不在本版修复范围**；若图片选择器/缩略图可读、但按路径读文件仍失败，属于已知边界。

## 可选二：实验性多开/分身手工验证（默认关闭）

> 仅当你的设备确实有“分身/多开”应用（SI 里能看到用户 999 的条目）且愿意验证时再做；不做也不影响基础灰测结论。开启/关闭会重启 SI，隔离会短暂中断。本版未改多开门禁与 server/daemon 补丁字节（仅 `restore` 在 SI 重启失败时改为 `fail`/rc1 并提示重启手机或手动启动 SI），步骤与 v2.2.4 相同，见第 5 步失败处理。

1. **只读预检**：

   ```sh
   su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh check'
   ```

   期望输出 10 个 `KEY=VALUE`：未开启时 `MULTIAPP_STATE=off`；`MULTIAPP_USERS` 含 `0,999`；`MULTIAPP_STATE=unsupported` 表示当前环境不满足（不修改文件，属预期，可跳过本项）。

2. **开启（可选）**：打开模块 WebUI → 右上角「实验性功能」→ 点开「多开/分身隔离」条目（默认收起）→ 开启并二次确认；或

   ```sh
   su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh apply'
   ```

   脚本会先备份 SI 文件到 `/data/adb/si-mount-fix/multiapp-backup/`（目录 700 / 文件 600），按需置不可变位，并重启 SI。再跑一次 `check`，期望输出中包含：`MULTIAPP_STATE=on`、`MULTIAPP_APPLIED=1`、`MULTIAPP_SERVER=patched`、`MULTIAPP_DAEMON=patched`、`MULTIAPP_RUNTIME=current`。

3. **分身隔离验证**：启动一个分身用户（user 999）的应用，找到它的 pid：

   ```sh
   su -c 'ps -A -o PID,USER,ARGS | grep u999_'
   su -c 'grep " /storage/emulated/0 " /proc/<pid>/mountinfo'
   ```

   期望 root 是 `/999/Android/data/<包>/sdcard`（源是分身自己的存储）；再对机主 user0 实例做同样检查，root 应仍是 `/0/Android/data/<包>/sdcard`（机主无回归）。

4. **关闭/还原**：WebUI 关闭，或

   ```sh
   su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh restore --force'
   ```

   `check` 期望 `MULTIAPP_STATE=off`；`lsattr /data/adb/storage-isolation/bin/daemon-v355 /data/adb/storage-isolation/bin/server-v355.dex` 应看不到 `i` 标志（SDK 37 两个文件）。

5. **失败处理**：`MULTIAPP_RUNTIME=stale` 或还原失败时，再执行 `restore --force` / `disable --force`；仍不行重启手机让 `ensure` 再对齐；**不要手工修改 SI 文件**。保留 `multiapp.log`、`multiapp.state`、`multiapp-backup/` 并回传。

6. **回传物**：上述各步 `check` 输出、`multiapp.log` 尾部、`lsattr` 结果；开启/关闭前后各一份 `su -c 'cat /proc/1/mountinfo | grep emulated'` 对比。

## 结果怎么看

- `PASS`：静态核对 + 解码单测 + 干跑扫描 + 运行观察全部通过（没有 FAIL）。
- `WARN`：不阻塞，但值得看一眼（例如观察期内出现“沙箱叠层”属正常；守护还在 boot_wait；某个 app 在窗口期自己重启了）。
  注意：`--full` 的 PASS 代表“没有无法归因的僵死/回滚残留”。自愈是否被直接验证，看 §7 的这三项：
  - `PASS 观察期内模块报告“沙箱重建”` → **重建自愈已直接验证**（最好结果）；
  - `WARN 受控实验期间有 N 条沙箱僵死(reason=old-fuse)` → 重挂换了新设备号、旧进程会话残留（上游真僵死，模块已正确提示），**判定通过但需重启列出的应用**，不算自愈失败；
  - 两者都没出现（未观察到重建）→ 应用可能已自行重启恢复，把报告发回即可，不要直接当成自愈失败。
- `FAIL`：把 `result.md` + 同目录文件发回；若失败项是“观察期新增沙箱僵死/回滚残留”，把 `new-daemon.log` 一起带上。
- 分身媒体读取与多开手工步骤的结果不在 `result.md` 里，请把 `check` 输出、成功/失败现象单独附上；未开启多开时基础灰测 PASS 即可。

## 注意

- 基础模式不会改模块/SI 配置、不会 kill 进程（只做只读检查与 dry-run 扫描；守护本身仍在正常跑）。
  `--full` 的 kill 实验会短暂影响所有应用的存储，属预期。
- **开启多开支持时跑 `--full`**：kill MediaProvider 会触发 FUSE 重挂，期间分身/SI 状态可能短暂异常，属预期；报告里请注明“多开是否开启”。
- `--full` 会 kill 系统 MediaProvider：系统会自动拉起并重挂 FUSE；期间所有 app 的媒体/存储会短暂异常，建议不在重要操作时跑。**这是唯一能在真机验证“重建自愈”的方式**。
  - 脚本从 `/sdcard` 启动时会**自动把自己复制到 `/data/local/tmp` 再执行**：因为 kill 后 FUSE 重挂会让 shell 无法继续读 `/sdcard` 上的脚本（实测会静默中断），复制到 tmpfs 才能把判定跑完。报告仍写到 `/sdcard`。
  - §7 的三种结果按上文“结果怎么看”判读：最好能看到 `沙箱重建`（直接验证重建链路）；若换新设备号则会出现 `reason=old-fuse` 的真僵死 WARN（判定通过、需重启应用）；两者都没有则算“未直接观察到自愈”，报告发回分析，不直接判失败。
  - **P0 证据边界**：如果本机 FUSE 设备号 minor 都 <256，旧解码算法也会算对，此时“重建成功”证明的是重建链路/分类/日志正确，**不能单独证明 minor≥256 的解码分支**；该分支由 §3 的假 stat 单测（1048620→0:300）和自动化 fixture 覆盖。
  - 它先做重挂检测（最多约 2 分钟）、再等模块自动重建（最多约 2 分钟，合计约 4 分钟）；如果重挂窗口内的失败退避（180 秒）挡住了自愈、又没有新事件触发，脚本会在退避到期后**手动跑一次模块自己的修复脚本**（与守护同一脚本、同样的安全边界和锁），以替代一次扫描；最多触发 2 次、每次观察约 30 秒。`--full` 通常 3–6 分钟，最坏约 8–9 分钟（含等待重挂/重建/退避），属正常。
  - 若某些 app 恰好在窗口期被系统重启/无沙箱，重启该应用即可让 SI 重建，这不是本次回归。
- 若手机有双开/工作资料（user 999），FUSE 重挂也会带上它，属正常。
- `--allow-bad`：仅当你**确认**干跑/观察期的沙箱问题来自已知旧问题或上游竞争时才使用——它会把沙箱问题降级为 WARN，可能掩盖真实回归；默认不要用。

## 回滚到 v2.2.4（重要）

**开启过多开支持时，先还原再降级**：v2.2.4 已包含多开还原逻辑，可作为回滚目标；不要再降到 v2.2.3（没有还原逻辑，会留下被改写且带 `+i` 的 SI 文件）。

1. 关闭多开：WebUI 关闭，或
   `su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh restore --force'`
2. 确认恢复干净：
   `su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh check'` 输出 `MULTIAPP_STATE=off`；
   `lsattr /data/adb/storage-isolation/bin/daemon-v355 /data/adb/storage-isolation/bin/server-v355.dex` 无 `i` 标志。
3. 再安装 v2.2.4 的 zip → 重启手机。
4. 回滚前先保留 `daemon.log`、`status.json`、`.repairs`、`multiapp.log`、`multiapp.state` 和报告目录，便于分析。

若只是普通回归（从未开启多开），安装 v2.2.4 的 zip → 重启即可，数据目录无需清理。

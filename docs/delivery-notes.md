# si-mount-fix v2.2.4 交付说明（灰色版本）

## 交付物

- 模块：v2.2.4 / versionCode 2240
- 兼容层：`main.dex` **不变**，101,308 B / `791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1`（与 v2.2.3 相同，可原地升级）
- 模块包：`si-mount-fix-v2.2.4.zip`，215,004 B / `64d96fcb50628c069089e454d6ea07245f07a89b7908f1035aeff10aff69685b`（构建可复现）
- 交付目录：工作区 `dist/v2.2.4/`；手机 `/sdcard/Download/DSH-Go/si-mount-fix-v2.2.4/`

## 本版内容

- 新增实验性功能「为多开/分身应用提供隔离支持」，默认关闭，在 WebUI 右上角「实验性功能」面板点开该条目后开启/关闭；不开启时默认行为与 v2.2.3 一致。
- WebUI 实验性功能面板改为可折叠条目：展开后默认只显示两个实验项（标题 + 状态），点开条目才展开说明、状态与操作；折叠态行内状态、动作完成提示、卡片徽标聚合、二次确认倒计时与窄屏/对比度等细节已完善。
- 适用范围（严格门禁）：Android 15/16/17；增强模块 v29.0.1（versionCode 89）；SI 版本 355；用户组合仅机主 + 分身用户 999。任一不满足会拒绝开启、不写文件；SI/系统/增强模块升级后自动关闭并尽量还原。
- 开启/关闭会改写 SI 核心文件（先备份，可还原）并重启 SI，隔离短暂中断。
- 其余为灰度期修复：SDK 35/36 不可变位副作用、关闭/卸载失败语义与备份保留、SI 版本未知/升级后自动关闭流程等（见 `CHANGELOG.md`）。

## 内容清单

| 文件 | 说明 |
|---|---|
| `si-mount-fix-v2.2.4.zip` | 模块包，Magisk / KernelSU 手动安装 |
| `gray-test.sh` / `gray-test-manifest.txt` | 真机只读灰测脚本与版本/哈希清单 |
| `README-GRAY-TEST.md` | 灰测说明（= 仓库 docs/gray-test.md），含实验性多开可选手工验证与回滚步骤 |
| `si-diag.sh` | 只读诊断脚本（issue 反馈用，已含多开状态） |
| `DELIVERY-NOTES.md` / `CHANGELOG.md` | 交付说明与更新日志 |
| `SHA256SUMS` | 本目录全部文件的校验清单（`sha256sum -c SHA256SUMS`） |

## 安装与验证边界

1. Magisk/KernelSU **手动安装** `si-mount-fix-v2.2.4.zip`，重启手机（确认开机守护 `status.json` 为 `mode=event reason=ok`，无需手动“重新守护”）。
2. 基础灰测：`su -c 'sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.4/gray-test.sh'`，预期 `PASS`（无 FAIL；已知 WARN 见说明）。
3. **实验性多开默认关闭，不是灰测必做项**。如需验证，按 `README-GRAY-TEST.md` 的「可选：实验性多开/分身手工验证」步骤执行；开启后关闭/卸载前请先 `si-multiapp.sh restore --force`。
4. 已知限制：只适配声明的 SI 版本与分身场景；未覆盖工作资料/多用户及其它 ROM 的多开实现；provider guard 结论沿用 v2.2.3 的验证记录（无新真机数据）。

## 更新检查说明

v2.2.4 的 GitHub Release 尚在发布流程中：`update.json` 指向的资产在 Release 创建前会 404。
**灰测请一律手动安装本目录 zip，不要在 Magisk 模块页点更新。** 正式发布后由发布流程核验资产 sha 与更新路径。

## 回滚

从未开启过多开：安装上一版（v2.2.3）zip → 重启即可，数据目录无需清理。

开启过多开：**不能直接降级**——先 WebUI 关闭或执行
`su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh restore --force'`，
确认 `check` 输出 `MULTIAPP_STATE=off` 且 `lsattr` 查看 SI 文件无 `i` 标志后，再安装 v2.2.3 zip → 重启；
回滚前保留 `daemon.log`、`status.json`、`.repairs`、`multiapp.log`、`multiapp.state` 与报告目录。

## 交付验证记录

- 构建：`SKIP_TESTS=1 sh tools/build.sh` 可复现（zip 内 20 文件 + 7 目录，脚本 755 / 其它 644）。
- 测试：`sh tools/run-tests.sh` 23 项全 PASS（约 290–300s）；`tools/multiapp.test.sh` 224 断言 bash/mksh 双 PASS；shellcheck `-S warning` 通过。
- 真机：设备已安装 v2.2.4 并重启，`si-multiapp.sh check` = on / applied / SDK37 / SI355 / server+daemon patched / runtime current / users 0,999；分身 user999 实例挂载 root=`/999/Android/data/<包>/sdcard`，机主 user0 root=`/0/...`；基础灰测（按本交付 manifest 逻辑）真机 PASS=33 / WARN=0 / FAIL=0。
- 说明：最终交付 zip 相对上述真机验证的候选包，差异仅为文档/测试、`CHANGELOG`/`README`、卸载脚本兜底与 `si-diag` 诊断段；常驻运行期脚本（守护/事件/修复/多开补丁脚本）与 `main.dex` 完全相同。

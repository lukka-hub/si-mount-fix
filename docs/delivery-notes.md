# si-mount-fix v2.2.5 交付说明（灰色版本）

## 交付物

- 模块：v2.2.5 / versionCode 2250（`module.prop` 描述带「（测试版）」；公开发布前移除或另行说明）
- 兼容层：`main.dex` **更新**，101,488 B / `5e45e38d9f847256ea505806ea5e4f2f920cba4551dec2ab74164266960d8ff9`；
  上一公开版 v2.2.4 的 101,308 B / `791d8433…` 在本版识别为可原地升级的旧链（`patched-legacy`）
- 模块包：`si-mount-fix-v2.2.5.zip`，`215817` B / `ea9b9a5b22f261340d856d325682d69fdd95e265aee79cfaccfaf87d188990b6`（构建后由发布负责人回填）
- 交付目录：工作区 `dist/v2.2.5/`；手机 `/sdcard/Download/DSH-Go/si-mount-fix-v2.2.5/`

## 本版内容

- **分身用户媒体读取修复（本版唯一 dex 变更）**：部分 ROM 的多开/分身用户（user 999）中，MediaProvider
  上报的 `_data`/fd 仍可能是机主空间 `/storage/emulated/0/...`；provider guard 旧版按
  `/storage/emulated/<用户>/` 的允许目录直接比对会误拒。本版仅对 user 999 把该前缀归一化为
  `/storage/emulated/999/...` 后再判定，系统媒体选择器、相册与缩略图恢复；未授权目录仍拒绝，机主
  应用判定不变。**范围限制**：只修 provider guard 的判定路径，不改 SI 的允许目录挂载源；按路径直读
  仍受 SI 挂载源限制。这是媒体读取路径的修复，**不是分身隔离的完整修复**。
- **旧版兼容补丁可原地升级**：v2.2.3/v2.2.4 的 101,308 B / `791d8433…` 显示「旧版注入」，可先备份
  （`main.dex.legacy.<时间戳>`）再升级到 v2.2.5 通用 dex；原版备份保留，可恢复。
- **诊断/提示/工程修复**：诊断脚本对新旧 dex 的版本标注修正；缺少原版备份时的升级/恢复提示改为
  真实可行路径；版本/哈希断言改为从 `module.prop` 与资产动态派生，补充发布文档一致性、旧补丁升级链
  与灰测包身份校验。
- **多开/分身隔离仍是默认关闭的实验性功能**（v2.2.4 引入；本版未改多开门禁与 server/daemon
  补丁字节，仅修复实验性多开 `restore` 在 SI 重启失败时误报 `ok`/rc0，现为 `fail`/rc1，并提示
  重启手机或手动启动 SI）：
  开启/关闭会重启 SI，隔离短暂中断；不开启时默认行为与 v2.2.4 一致。说明见仓库 `docs/multiapp.md`
  与交付目录 `README-GRAY-TEST.md` 的「可选二」。

## 内容清单

| 文件 | 说明 |
|---|---|
| `si-mount-fix-v2.2.5.zip` | 模块包，Magisk / KernelSU 手动安装 |
| `gray-test.sh` / `gray-test-manifest.txt` | 真机只读灰测脚本与版本/哈希清单 |
| `README-GRAY-TEST.md` | 灰测说明（= 仓库 docs/gray-test.md），含分身媒体读取可选手工验证与回滚步骤 |
| `si-diag.sh` | 只读诊断脚本（issue 反馈用，已含新 dex 与多开状态） |
| `DELIVERY-NOTES.md` / `CHANGELOG.md` | 交付说明与更新日志 |
| `SHA256SUMS` | 本目录全部文件的校验清单（`sha256sum -c SHA256SUMS`） |

## 安装与验证边界

1. Magisk/KernelSU **手动安装** `si-mount-fix-v2.2.5.zip`，重启手机（确认开机守护 `status.json` 为
   `mode=event reason=ok`，无需手动“重新守护”；装好后不重启会仍是旧守护，灰测结论不可信）。
2. 基础灰测：`su -c 'sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.5/gray-test.sh'`，预期 `PASS`
   （无 FAIL；已知 WARN 见说明）。
3. **分身媒体读取是可选的手工验证项**（见 `README-GRAY-TEST.md`）：在分身用户 999 的应用里打开系统
   图片/文件选择器或相册，应能看到并读取 SI **已授权**目录（如 DCIM/Pictures/Download）中的图片与
   缩略图；未授权目录仍不可见；机主应用无回归。没有分身场景的设备跳过即可。
4. **实验性多开默认关闭，不是灰测必做项**。如需验证，按 `README-GRAY-TEST.md` 的「可选二：实验性
   多开/分身手工验证」执行；开启后关闭/卸载前请先 `si-multiapp.sh restore --force`。

## 已知限制

- 仅适配分身用户 **999**；其它 clone 用户号、工作资料/多用户不生效。
- **q0.h**：query/delete 对 `relative_path IS NULL` 行的 `_data LIKE` 兜底仍按 `/storage/emulated/999/…`
  拼参数，个别 owner 行可能被查询过滤；设备实测 `relative_path IS NULL` 为 0 条，**无实害样本**，
  本版不改 dex。
- **`/mnt/pass_through/...` 未覆盖**（待真实样本）；若 MediaProvider fd 走该形态，仍按原有未知/外置
  逻辑处理。
- **`r.d` 的 clone fd 分支仅静态验证**；`r.c` 两处有合成 harness 证据。真机分身应用端到端（图库/
  选择器）回归需由本次灰测补齐。
- 旧版 dex 升级/恢复只认有效原版备份；没有原版备份时无法恢复原版。

## 更新检查说明

v2.2.5 的 GitHub Release 尚在发布流程中：合并 `main` 后、Release 创建成功前，`update.json` 指向的
资产会 404。**灰测请一律手动安装本目录 zip，不要在 Magisk 模块页点更新。** 正式发布后由发布流程
核验资产 sha 与更新路径，并尽快完成 tag/Release，缩短 404 窗口。

## 回滚到 v2.2.4

从未开启过多开：安装 v2.2.4 的 zip → 重启即可，数据目录无需清理。

开启过多开：**先还原再降级**——WebUI 关闭，或
`su -c 'sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh restore --force'`；确认
`check` 输出 `MULTIAPP_STATE=off`、`lsattr` 查看 SI 文件无 `i` 标志后，再安装 v2.2.4 zip → 重启。
回滚前保留 `daemon.log`、`status.json`、`.repairs`、`multiapp.log`、`multiapp.state` 与报告目录。

v2.2.4 已包含多开还原逻辑，可直接作为回滚目标；不要再降到 v2.2.3（无还原逻辑，会留下被改写且带
`+i` 的 SI 文件）。

## 交付验证记录

- 构建与全量测试由发布负责人在交付阶段执行：`TMPDIR=<独立目录> sh tools/run-tests.sh` 全绿、
  `shellcheck -x -S warning` 干净、`SKIP_TESTS=1 sh tools/build.sh` 可复现后，先回填本说明
  「交付物」段的 zip 大小与 sha256，再生成交付目录（交付目录中的 DELIVERY-NOTES.md 不应再含
  未回填的占位）。
- 交付后核对：`sha256sum -c SHA256SUMS` 全 OK；`gray-test-manifest.txt` 的 `version`/`sha_dex` 与
  `unzip -p si-mount-fix-v2.2.5.zip module.prop`、zip 内 `assets/main.dex` 一致。
- 真机记录以灰测报告为准：本版没有新增真机端到端分身应用回归，灰测结论按实际报告回填。

# si-mount-fix v2.2.2 交付说明（灰测包）

- 版本：v2.2.2 / versionCode 2220；`main.dex` 不变（100,172 B / `55703d62…`）。
- 变更：`dev_of_path` FUSE dev_t 解码回归修复（旧实现按 `/256`、`%256` 拆，minor≥256 必错）；
  僵死/回滚/同源叠层三分类；重建并发叠层和解；eventd 按 `kind|pkg|pid|uid|ns` 去重 +
  身份字段；`.repairs` reason；`status.json` 增加 `sandbox_overlay`。
- 构建：`sh tools/build.sh`（构建前跑全量测试 21 项含慢测试）通过；zip 可复现：
  `si-mount-fix-v2.2.2.zip` = 183,582 B / `ebf45691ee6ae56a923810a980196767a5cf8c1eb3f61a451b2b7508c41ffd3e`。
- 交付目录（工作区 `dist/v2.2.2/`，手机同目录 `/sdcard/Download/DSH-Go/si-mount-fix-v2.2.2/`）：
  - `si-mount-fix-v2.2.2.zip`（sha 见上）
  - `gray-test.sh`（sha 以 `gray-test-manifest.txt` 为准）
  - `gray-test-manifest.txt`（版本/模块内文件哈希清单）
  - `SHA256SUMS`（本目录内文件，`cd` 到目录后 `sha256sum -c SHA256SUMS` 应全 OK）
  - `README-GRAY-TEST.md`（安装/运行/结果解读）
- 使用：Magisk/KernelSU 安装 zip → **重启手机** → 跑
  `su -c 'sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.2/gray-test.sh'`（只读，约 1–2 分钟）；
  可选 `--full`（kill MediaProvider 验证 FUSE 重挂后的重建/分类，会二次确认，3–6 分钟，最坏 8–9 分钟）。
  FAIL/WARN 把整个 `gray-test-<时间戳>/` 目录发回。
- 回滚：Magisk 安装上一版 zip → 重启；`/data/adb/si-mount-fix/` 数据兼容，无需清理。

## 真机实测记录（2026-12-07，OnePlus PJZ110 / Android 17）

- 安装 v2.2.2 并重启；守护 version=2.2.2、reason=ok；基础灰测 **PASS=31 / WARN=0 / FAIL=0**（多次）。
- kill MediaProvider 实测：FUSE 重挂后模块报告 `沙箱重建`（14:19 共 6 次、14:49 共 1 次），
  重挂后状态可恢复；期间 9 条 `沙箱僵死 reason=old-fuse` 全部落在两次 kill 的重挂窗口内，
  是换新 FUSE 设备号后旧会话残留（上游真僵死，模块正确提示），重启对应应用后清除，无伪僵死/回滚。
- **最终交付版脚本复测（15:19/15:20）**：基础灰测 **PASS=33/0/0**（新增真实挂载解码交叉校验）；
  `--full` **PASS=36/WARN=2/FAIL=0**（重挂检测 0:226→0:227、实验开始后无新增 `/@sandbox failed`；
  7 条 `old-fuse` 真僵死 WARN 已列出应用，重启后清除）。
- **P0 证据边界（重要）**：本机 user0 FUSE 在测试 boot 内为 `0:235→0:150→0:226`，minor 均 <256，
  旧解码算法同样会算对——所以真机 `--full` 的“重建成功”直接证明的是**重建链路/分类/日志**；
  `minor≥256` 解码分支由 §3 假 stat 单测（1048620→0:300）、自动化 test 70 以及 user999 真实挂载
  （`0:428`，旧算法会算成 4096:172）交叉覆盖，不能仅凭 user0 的重建结果宣称该分支已在真机触发。
- 三类日志分支：真机仅实际出现 `old-fuse stale`（均属真僵死、可归因）；`rollback`（他源残留）与
  `sandbox_overlay`（同源叠层）本机未出现，由单测/fixture 覆盖——属预期低频，不是漏测。

## 发布信息（GitHub）

- Release：https://github.com/lukka-hub/si-mount-fix/releases/tag/v2.2.2
- tag `v2.2.2` → commit `02f22aa`（main）；CI（shellcheck + 21 tests + build）全绿，release job 自动发布。
- 官方资产 `si-mount-fix.zip` = 183,582 B / `ebf45691…`（与本包内 zip 一致；按“以 v2.2.0 为基线、
  v2.2.1 标注为内部版”的用户视角重写发布说明后重建，模块脚本/`main.dex` 未变，仅 CHANGELOG/README 更新）。
- **用户升级路径**：上一个公开发布版是 v2.2.0；v2.2.1 是内部测试版、未发布，用户从 v2.2.0 直接升到
  v2.2.2 即可，一次获得全部修复/优化。v2.2.0 旧 dex 在面板显示「旧版注入」可一键升级，逻辑与以往一致；
  对照见仓库 `docs/version-compat.md`。
- `update.json` 的 v2.2.2 zipUrl 已可用（302→200）。

## 发布前注意

1. Release 已发布（见上）。后续版本仍需**先合并/推送 main 的 update.json，再打 tag**，否则 release job 会拒绝。
2. 本次改动已提交到 `main`，并随 `v2.2.2` tag 由 GitHub Actions 自动构建/发布 Release（CI 流程见
   `.github/workflows/ci.yml`：tag 必须在 main 上、main 的 update.json 必须已是本版本）。
   仓库内**不要**提交本机未跟踪的 `tools/si-diag*`、`tools/si-oneclick.sh`、`probe/fullprobe*` 等
   （会让 CI shellcheck 变红）。
3. 重新生成交付：`sh tools/release-graytest.sh`（会重建构建+测试并同步 dist 与手机目录；
   本交付目录的 DELIVERY-NOTES 即由 `docs/delivery-notes.md` 生成）。

# si-mount-fix v2.2.3 交付说明

## 交付物

- 模块：v2.2.3 / versionCode 2230
- 兼容层：`main.dex` 101,308 B / `791d8433…`（v2.2.2 为 100,172 B / `55703d62…`，可原地升级）
- 模块包：`si-mount-fix-v2.2.3.zip`，191,930 B / `d0dfa09a210980ff9986ee681c5d7471f4f50c733d4c7a9f8605575f78c3076b`（构建可复现）
- 交付目录：工作区 `dist/v2.2.3/`；手机 `/sdcard/Download/DSH-Go/si-mount-fix-v2.2.3/`

## 内容清单

| 文件 | 说明 |
|---|---|
| `si-mount-fix-v2.2.3.zip` | 模块包，Magisk / KernelSU 安装 |
| `gray-test.sh` / `gray-test-manifest.txt` | 真机只读灰测脚本与版本/哈希清单 |
| `README-GRAY-TEST.md` | 灰测说明（= 仓库 docs/gray-test.md） |
| `si-diag.sh` | 只读诊断脚本（issue 反馈用） |
| `DELIVERY-NOTES.md` / `CHANGELOG.md` | 交付说明与更新日志 |
| `SHA256SUMS` | 本目录全部文件的校验清单（`sha256sum -c SHA256SUMS`） |

## 安装与验证边界

1. Magisk/KernelSU 安装 `si-mount-fix-v2.2.3.zip`，重启手机（先确认开机守护正常，无需手动“重新守护”）。
2. 打开模块 WebUI →「兼容性检测」→ 应用/升级到通用 dex，按提示重启。
3. 用 `DCIMGrid-fullprobe.apk` 在 SI 隔离 + 仅授权 DCIM 的配置下验证：`open=60/60`、`thumb=12/12`、列表非空。
4. 可选：`gray-test.sh` 基础 / `--full`，把报告回传。
5. 已知限制见 `docs/main-dex-capabilities.md`；无其他品牌真机、无真实 SD 卡，相关结论来自静态/模拟验证。

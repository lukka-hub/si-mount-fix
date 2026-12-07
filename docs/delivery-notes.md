# si-mount-fix v2.2.2 交付说明

## 版本

- 模块：v2.2.2 / versionCode 2220
- 基线：上一公开发布版 v2.2.0；v2.2.1 为内部测试版，未发布，变更已并入本版
- 兼容层：`main.dex` 100,172 B / `55703d62…`（v2.2.0 为 99,840 B / `5e342a66…`）

## 变更摘要

- 修复 FUSE 重挂后沙箱重建失败（dev_t 解码回归）
- 修复 Android 17 / HyperOS 4 相册与 DCIM 读取被误拒
- 修复面板 / WebUI 红字误报与混合挂载层误判
- 沙箱状态分级与事件去重，减少重复提示
- 重建自愈：自动重建；并发挂载自动和解；无法自愈时提示重启应用

## 交付物

目录：工作区 `dist/v2.2.2/`；手机 `/sdcard/Download/DSH-Go/si-mount-fix-v2.2.2/`

| 文件 | 说明 |
|---|---|
| `si-mount-fix-v2.2.2.zip` | 模块包，183,086 B / `72d08e48…`，Magisk / KernelSU 安装 |
| `gray-test.sh` | 设备侧灰测脚本，`e49588d7…` |
| `gray-test-manifest.txt` | 版本与文件哈希清单 |
| `SHA256SUMS` | 交付目录校验（`cd` 后 `sha256sum -c`） |
| `README-GRAY-TEST.md` | 灰测说明 |

## 使用

1. 安装 `si-mount-fix-v2.2.2.zip`，重启手机。
2. 基础灰测（只读）：`su -c 'sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.2/gray-test.sh'`
3. 可选自愈实验：`--full`（kill MediaProvider，二次确认，约 3–6 分钟）。
4. 回滚：安装上一版 zip 后重启，数据目录兼容。

## 验证记录（OnePlus PJZ110 / Android 17）

- 基础灰测 PASS=33 / WARN=0 / FAIL=0
- `--full` PASS=36 / WARN=2 / FAIL=0（重挂后观察到 `沙箱重建`；`old-fuse` 真僵死按预期 WARN，重启应用后恢复）
- 构建可复现，全量测试 21 项通过，shellcheck 通过

## 发布

- Release：https://github.com/lukka-hub/si-mount-fix/releases/tag/v2.2.2
- tag `v2.2.2` 指向发布提交；`update.json` 已指向 v2.2.2 资产
- 兼容性检测与旧版 dex 升级逻辑不变，详见仓库 `docs/version-compat.md`

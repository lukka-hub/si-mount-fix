# 版本与 main.dex 兼容对照

适用：`si-mount-fix` v2.2.2（versionCode 2220）及其兼容层 `main.dex`。

## 关键事实

- **v2.2.1 更新过 `main.dex`**：`99,840 B / 5e342a66…` → **`100,172 B / 55703d62…`**。
- v2.2.1 **没有单独发版**（GitHub 上 tag 从 `v2.2` 直接到 `v2.2.2`），所以从 v2.2.0 直接升到
  v2.2.2 会一次带上 v2.2.1 的全部变更（dex + DCIM provider guard 修复 + WebUI 误报修复 + 层保护）。
- **v2.2.2 没有改 `main.dex`**：相对 v2.2.1 仍是 `100,172 B / 55703d62…`，只改挂载自愈与
  沙箱状态分类/日志。文档里「本版不改兼容层」只表示 v2.2.2 相对 v2.2.1 未动，**不表示从
  v2.2.0 以来没动过**。

## 兼容性判定（`scripts/si-patch.sh`）

`collect_state()` 按下面顺序判定当前 `zygisk-storage-isolation/main.dex`：

| 当前 main.dex 来源 | 大小 / sha256 前缀 | 判定 STATE | 面板/`check` 会提示 | 可执行动作 |
|---|---|---|---|---|
| v2.2.2 / v2.2.1 通用 dex | 100,172 / `55703d62…` | `patched` | 已注入（重启手机生效） | 恢复原版 |
| **v2.2.0 通用 dex** | 99,840 / `5e342a66…` | `patched-legacy` | **旧版注入**（LEGACY=1）· 可升级到通用版 | 升级 / 恢复原版 |
| v2.1 通用 dex | 92,856 / `2f3ca326…` | `patched-legacy` | 旧版注入 | 升级 / 恢复 |
| 中间版 | 99,804 / `f7ffc4b5…` | `patched-legacy` | 旧版注入 | 升级 / 恢复 |
| v1.5.8 自建补丁 | 88,336 / `5413a01b…` | `patched-legacy` | 旧版注入 | 升级 / 恢复 |
| 官方原版 | 90,740 / `a407674b…` | `original` | 未注入 | 应用补丁 |
| 其他哈希/大小 | — | `unknown` | 版本/哈希不匹配，未动 | 有有效原版备份时可强制恢复 |

- 代码位置：`scripts/si-patch.sh` 的 `ORIGINAL_SHA`、`PATCH_SHA/SIZE`、
  `PREV_PATCH_SHA_V22`、`PREV_PATCH_SHA_21`、`PREV_PATCH_SHA_MID`、`LEGACY_PATCH_SHA`，
  以及 `collect_state()` / `print_check()`。
- 面板文案：`patched-legacy` → 「旧版注入」+「升级到通用版」按钮；
  `check` 输出「兼容性检测：旧版注入（…；可升级到通用版，或恢复原版）」。
- 升级会先把旧 dex 备份为 `main.dex.legacy.<时间戳>`，再写入通用 dex；原版备份保留，可随时恢复。

## 结论

「在 v2.2 环境下读到 v2.0 版本会提示旧版本」是**预期行为**，和以前 v2.2.0 识别 v2.1 旧注入
的逻辑完全一致：只提示、不阻断；用户在面板点「升级到通用版」即完成兼容层更新，重启后生效。

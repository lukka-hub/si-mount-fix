#!/system/bin/sh
# 交付脚本的 Android grep/命令可移植性静态检查
#
# 背景：Android 的 grep 是 toybox（或 Magisk 自带 BusyBox），**不支持** GNU 扩展的
# BRE 分支 `\|`（只有 -E/ERE 支持 `|`），也不支持 `grep -P`。灰测脚本曾用
# `grep -q 'major\|>> 8'`，在容器 GNU grep 上通过、在真机 toybox/BusyBox 上恒失败，
# 导致正确安装 v2.2.2 时灰测 §3 永远报 FAIL（v2.2.2 最终门审查 blocker B1）。
# 本测试对“会随交付/在设备上运行”的 shell 脚本做静态扫描，防止同类写法回归；
# 并自带正反控制样例，确保检测器本身不是恒真/恒假。
#
# 覆盖文件：打包脚本（service/action/uninstall/scripts/*.sh）+ 交付工具
# （tools/gray-test.sh、tools/release-graytest.sh）。webroot 是 JS，不在此列。
#
# 用法：sh tools/portability.test.sh
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

# 检测器：输出所有“像 grep 且带 BRE \\| / -P，但没有 -E/egrep”的非注释行。
# 参数：$1=文件
scan_bad_lines() {
  awk '
    /^[ \t]*#/ { next }
    index($0, "grep") == 0 { next }
    ($0 ~ /grep[ \t]+-[^ \t]*P/) { print FILENAME ":" FNR ": " $0; next }
    index($0, "\\|") > 0 {
      if ($0 ~ /grep[ \t]+-[^ \t]*E/ || $0 ~ /--extended-regexp/ || $0 ~ /egrep/ || $0 ~ /grep[ \t]+-[^ \t]*F/) next
      print FILENAME ":" FNR ": " $0
    }
  ' "$1"
}

FILES="service.sh action.sh uninstall.sh tools/gray-test.sh tools/release-graytest.sh tools/si-diag.sh"
for f in scripts/*.sh; do
  [ -f "$f" ] && FILES="$FILES $f"
done

found=0
for f in $FILES; do
  [ -f "$f" ] || continue
  out=$(scan_bad_lines "$f" 2>/dev/null)
  if [ -n "$out" ]; then
    bad "$f 使用了 Android grep 不支持的写法（GNU BRE \\| 或 -P）："
    printf '%s\n' "$out" | while IFS= read -r line; do
      printf '       %s\n' "$line"
    done
    found=$((found + 1))
  fi
done
[ "$found" = 0 ] && ok "交付脚本未使用 GNU grep 专有写法（BRE \\| / -P）"

# ---------- 检测器自检（防止恒真/恒假） ----------
T=${TMPDIR:-/tmp}/si-portability-test.$$
trap 'rm -rf "$T"' EXIT INT TERM HUP
mkdir -p "$T" || exit 1
printf "%s\n" "grep -q 'major\\|>> 8' \"\$F\"" > "$T/bad1.sh"
printf "%s\n" "grep -qP 'x' \"\$F\"" > "$T/bad2.sh"
printf "%s\n" "grep -qE 'major|>> 8' \"\$F\"" > "$T/good1.sh"
printf "%s\n" "grep -qF 'a|b' \"\$F\"" > "$T/good2.sh"
printf "%s\n" "# grep -q 'a\\|b' example" > "$T/comment.sh"
r_bad1=$(scan_bad_lines "$T/bad1.sh")
r_bad2=$(scan_bad_lines "$T/bad2.sh")
r_good1=$(scan_bad_lines "$T/good1.sh")
r_good2=$(scan_bad_lines "$T/good2.sh")
r_comment=$(scan_bad_lines "$T/comment.sh")
[ -n "$r_bad1" ] && ok "检测器能抓到 BRE \\| 反例" || bad "检测器漏报 BRE \\| 反例（恒假风险）"
[ -n "$r_bad2" ] && ok "检测器能抓到 grep -P 反例" || bad "检测器漏报 grep -P 反例（恒假风险）"
[ -z "$r_good1" ] && ok "检测器不误报 grep -E 正例" || bad "检测器误报 grep -E：$r_good1"
[ -z "$r_good2" ] && ok "检测器不误报 grep -F 正例" || bad "检测器误报 grep -F：$r_good2"
[ -z "$r_comment" ] && ok "检测器跳过注释行" || bad "检测器把注释当代码：$r_comment"

# ---------- 灰测脚本的子 shell 可移植性（v2.2.2 最终门 blocker B1b） ----------
# Android 上 PATH 里的 sh 可能是 Magisk BusyBox；BusyBox sh 的 stat 是内建 applet，
# 会绕过 gray-test §3 故意放进 PATH 的假 stat → 正确安装时 §3 恒 FAIL。
# 因此 gray-test 必须显式用 /system/bin/sh（RUNSH），不能用裸 `sh -c` 承担假 stat 测试。
GT=tools/gray-test.sh
if [ -f "$GT" ]; then
  if grep -q 'RUNSH=/system/bin/sh' "$GT" && grep -q '"\$RUNSH" -c' "$GT"; then
    ok "gray-test 用系统 mksh（RUNSH=/system/bin/sh）跑子 shell 假 stat 测试"
  else
    bad "gray-test 未显式使用 /system/bin/sh 子 shell（BusyBox 内建 stat 会绕过 PATH 假 stat）"
  fi
  # 裸 `sh -c` + GRAY_STAT_D 的组合是危险写法（PATH stub 会被 BusyBox 内建绕过）
  if grep -nE 'GRAY_STAT_D=[^ ]* sh -c' "$GT" >/dev/null 2>&1; then
    bad "gray-test 仍有裸 sh -c 假 stat 调用（应改为 RUNSH=/system/bin/sh 再 -c）"
  else
    ok "gray-test 没有裸 sh -c 假 stat 调用"
  fi
  # 自检：确认上面的检测表达式不是恒假（构造反例必须被抓到）
  printf '%s\n' "R=\$(PATH=x GRAY_STAT_D=1 sh -c 'dev_of_path /x')" > "$T/gtbad.sh"
  if grep -nE 'GRAY_STAT_D=[^ ]* sh -c' "$T/gtbad.sh" >/dev/null 2>&1; then
    ok "子 shell 检测器能抓到裸 sh -c 反例"
  else
    bad "子 shell 检测器漏报裸 sh -c（恒假风险）"
  fi
else
  bad "缺少 tools/gray-test.sh"
fi

# 真机可用性提示：不是硬断言（容器 GNU grep 与设备不同），只打印环境。
if grep --version 2>/dev/null | grep -qi busybox; then
  ok "当前 grep 是 BusyBox（与真机更接近）"
elif grep --version 2>/dev/null | grep -qi 'GNU'; then
  ok "当前 grep 是 GNU（容器/CI；真机为 toybox，故需要本静态检查兜底）"
fi

echo
[ "$fail" = 0 ] && { echo "portability.test: PASS"; exit 0; }
echo "portability.test: FAIL"; exit 1

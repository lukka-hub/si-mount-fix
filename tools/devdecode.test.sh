#!/system/bin/sh
# dev_of_path() 设备号解码回归（从真实脚本提取函数文本，在子 shell 里喂假 stat）
#
# 背景（v2.2.1 回归）：dev_of_path() 曾用 `major=d/256; minor=d%256` 拆 stat %d，
# 内核 dev_t 实际是 new_encode_dev() 的 12:20 兼容编码：
#   raw = (major << 8) | (minor & 0xff) | ((minor & ~0xff) << 12)
# 本机 FUSE 设备号 0:300 的 raw=1048620（0x10002C），旧算法算成 4096:44，
# 导致 rebuild 的 bind 后校验永远失败（0:300 → 4096:44），沙箱不能自愈。
#
# 覆盖：
#   1) 从 scripts/fix-si-mounts.sh 提取 dev_of_path() 函数文本（不执行脚本主体）；
#   2) 假 stat 回放 raw dev_t：1048620→0:300、65061→254:37、50→0:50；
#   3) 回归有效性（反例）：旧算法 /256、%256 在 1048620 上确实 != 0:300
#      （得到已知坏值 4096:44，证明本测试不是恒真）；
#   4) 非数字/空 stat 输出 → ?（fail-closed，不炸算术）；
#   5) 生产接线：脚本仍走 `stat -c %d`，rebuild 仍用 dev_of_path 校验，
#      且 SI_TEST_FDEV/SI_TEST_SRC_DEV 短路仍在（测试 fixture 的固定输入路径）。
#
# 用法：sh tools/devdecode.test.sh
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1
FIX=scripts/fix-si-mounts.sh

# 解释器可移植：默认 Android 的 /system/bin/sh；缺失回退 mksh → sh（容器里用 sh）。
TEST_SH=${SI_TEST_SH:-/system/bin/sh}
if ! { command -v "$TEST_SH" >/dev/null 2>&1 && "$TEST_SH" -c ':' >/dev/null 2>&1; }; then
  TEST_SH=$(command -v mksh 2>/dev/null)
fi
if [ -z "$TEST_SH" ] || ! { command -v "$TEST_SH" >/dev/null 2>&1 && "$TEST_SH" -c ':' >/dev/null 2>&1; }; then
  TEST_SH=$(command -v sh 2>/dev/null)
fi
if [ -z "$TEST_SH" ] || ! { command -v "$TEST_SH" >/dev/null 2>&1 && "$TEST_SH" -c ':' >/dev/null 2>&1; }; then
  echo "找不到可用的 sh（可用 SI_TEST_SH=... 指定）"; exit 1
fi

T=${TMPDIR:-/tmp}/si-devdecode-test.$$
trap 'rm -rf "$T"' EXIT INT TERM HUP
BIN=$T/bin; FUNC=$T/dev_of_path.sh
MNT=/mnt/user/0/emulated
mkdir -p "$BIN" || exit 1

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

# 从脚本提取 dev_of_path()：从 `dev_of_path() {` 到顶格 `}` 为止，不 source 脚本主体。
awk '
  !on && /^dev_of_path\(\) \{/ { on = 1 }
  on { print }
  on && /^}$/ { exit }
' "$FIX" > "$FUNC" 2>/dev/null
[ -s "$FUNC" ] && ok "从 $FIX 提取出 dev_of_path() 函数文本（$(wc -l < "$FUNC") 行）" \
  || bad "没有从 $FIX 提取到 dev_of_path()"
grep -qF 'stat -c' "$FUNC" 2>/dev/null \
  && ok "提取的函数包含生产解码路径（stat -c %d）" || bad "提取的函数里没有 stat -c"
# 用具体代码片段断言（不用 '0xfff' 这种注释也能满足的弱断言）：
# major=(d>>8)&0xfff 与 minor=(d&0xff)|((d>>12)&0xfff00) 两条都要在函数正文里。
grep -qF '(_dop >> 8) & 0xfff' "$FUNC" 2>/dev/null \
  && ok "提取的函数包含 major 解码片段 (_dop >> 8) & 0xfff" \
  || bad "提取的函数缺 major 解码片段：$(cat "$FUNC" 2>/dev/null)"
grep -qF '(_dop & 0xff) | ((_dop >> 12) & 0xfff00)' "$FUNC" 2>/dev/null \
  && ok "提取的函数包含 minor 解码片段 (_dop & 0xff) | ((_dop >> 12) & 0xfff00)" \
  || bad "提取的函数缺 minor 解码片段：$(cat "$FUNC" 2>/dev/null)"
grep -q 'target_action_shell' "$FUNC" 2>/dev/null \
  && bad "提取越界（混入了后面的函数）" || ok "提取只到 dev_of_path() 的闭合 }，没有执行脚本主体"

# 假 stat：不读路径，直接回放固定的 raw dev_t（dev_of_path 的输入源）。
cat > "$BIN/stat" <<'S'
#!/bin/sh
printf '%s\n' "${SI_TEST_FAKE_D:-}"
S
chmod 755 "$BIN/stat"

dev_of() {  # $1=raw dev_t -> 解码结果（子 shell，显式关掉 SI_TEST 短路）
  PATH="$BIN:$PATH" SI_TEST=0 SI_TEST_FDEV='' SI_TEST_SRC_DEV='' SI_TEST_FAKE_D="$1" \
    "$TEST_SH" -c '. "$1"; dev_of_path "$2"' _ "$FUNC" "$MNT"
}
check() {  # $1=说明 $2=期望 $3=raw
  _got=$(dev_of "$3")
  [ "$_got" = "$2" ] && ok "$1：$3 → $_got" || bad "$1：$3 → $_got（应为 $2）"
}

check "FUSE 0:300（minor>=256，旧回归现场）" "0:300" 1048620
check "f2fs 254:37（minor<256，旧算法碰巧对）" "254:37" 65061
check "小设备号 0:50（既有 fixture 值）" "0:50" 50
# 交叉核对：0:300 的编码换回来是 1048620（防期望值写错）。
[ $(( (0 << 8) | (300 & 0xff) | ((300 & 0xff00) << 12) )) = 1048620 ] \
  && ok "raw 1048620 与 new_encode_dev(0:300) 一致（期望值自检）" \
  || bad "1048620 不是 new_encode_dev(0:300)，测试期望值写错"

# 容错：非数字/空输出 → ?（不要拿空串做算术，否则脚本会崩或静默错）。
_got=$(dev_of '12x')
[ "$_got" = "?" ] && ok "非数字 stat 输出 → ?（fail-closed）" || bad "非数字输出解码成 $_got（应为 ?）"
_got=$(dev_of '')
[ "$_got" = "?" ] && ok "空 stat 输出 → ?（fail-closed）" || bad "空输出解码成 $_got（应为 ?）"

# 回归有效性：旧算法在 1048620 上必须不等于 0:300 —— 否则本测试恒真、抓不到回归。
_old_major=$((1048620 / 256))
_old_minor=$((1048620 % 256))
_old="$_old_major:$_old_minor"
[ "$_old" = "4096:44" ] && ok "旧算法 /256、%256 在 1048620 上确实得到 4096:44（已知坏值）" \
  || bad "旧算法坏值变了：$_old（预期 4096:44）"
_new=$(dev_of 1048620)
[ "$_old" != "$_new" ] \
  && ok "旧算法 $_old ≠ 新解码 $_new（回归测试非恒真）" \
  || bad "旧算法与新解码相同（$_old），这个用例抓不到回归"

# 生产接线：确认被测函数就是 rebuild 校验用的那个，且 fixture 短路仍在。
grep -qF 'stat -c' "$FIX" 2>/dev/null \
  && ok "生产路径仍用 stat -c 取设备号（不依赖 mountinfo 字符串）" \
  || bad "生产路径没有 stat -c"
grep -qF '_rb_exp=$(dev_of_path "$rb_src")' "$FIX" 2>/dev/null \
  && ok "rebuild 沙箱校验仍调用 dev_of_path（修函数即修生产路径）" \
  || bad "rebuild 校验没有调用 dev_of_path"
grep -qF 'SI_TEST_SRC_DEV' "$FIX" 2>/dev/null && grep -qF 'SI_TEST_FDEV' "$FIX" 2>/dev/null \
  && ok "SI_TEST_FDEV/SI_TEST_SRC_DEV 短路仍在（fixture 固定输入）" \
  || bad "测试短路被删（fixture 可能行为变化）"
_got=$(PATH="$BIN:$PATH" SI_TEST=1 SI_TEST_FDEV=0:50 SI_TEST_SRC_DEV='' SI_TEST_FAKE_D=1048620 \
  "$TEST_SH" -c '. "$1"; dev_of_path "$2"' _ "$FUNC" "$MNT")
[ "$_got" = "0:50" ] && ok "SI_TEST_FDEV=0:50 短路仍生效（fixture 路径未破坏）" \
  || bad "SI_TEST_FDEV 短路失效：得到 $_got"

echo
[ "$fail" = 0 ] && { echo "devdecode.test: PASS"; exit 0; }
echo "devdecode.test: FAIL"; exit 1

#!/system/bin/sh
# 沙箱日志格式与去重（真实 si-mount-eventd.sh + fix stub）
#
# 覆盖：
#   1) gone 日志带 pid/uid/ns/reason/isolated，统一标“下一轮重试”（gone 都写退避）；
#   2) na（isolated/无 storage）日志带同样字段并标“跳过”；
#   3) 报告每轮都变（模拟其它包事件）时，同一事件的 gone/na 仍只记一次（退避期不刷日志）；
#   4) 重建成功、或事件从报告里消失（SI 自愈）后，下一次真丢沙箱还能再记一条；
#   5) stale/rollback/overlay/skip 也纳入 kind|pkg|pid|uid|ns 签名去重：报告每轮变化
#      时同一事件只记一次；文案分别含“沙箱僵死/沙箱回滚残留/沙箱叠层”；
#      status.json 的 sandbox_stale/sandbox_rollback/sandbox_overlay 从 RESULT 置位；
#   6) 事件在某一轮从报告消失、下一轮重现时，必须清掉旧签名并重新记一条；
#   7) F1 回归（>100 持续事件）：每轮 120 条内容不变的 stale + 1 条变化事件，跨 ≥3 轮
#      每条恰好 1 条、总数恰 120（旧版“只留最后 100 签名”的截断会让最旧 20 条重放 >120）；
#   8) F3：stale 日志带 dev= / owner=（old-fuse 的 dev、identity 的 owner 不再丢）；
#   9) status.sandbox_overlay 1→0：某轮 RESULT 带 sandbox_overlay → 1，事件消失的下一轮 → 0。
#
# 用法：sh tools/sandboxlog.test.sh
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1
DAEMON=scripts/si-mount-eventd.sh
# 解释器可移植：默认 Android 的 /system/bin/sh；缺 read -t 的 shell 跳过本测试。
DSH=${SI_TEST_SHELL:-${SI_TEST_SH:-/system/bin/sh}}
if ! { command -v "$DSH" >/dev/null 2>&1 && "$DSH" -c ':' >/dev/null 2>&1; }; then
  DSH=$(command -v mksh 2>/dev/null)
fi
if [ -z "$DSH" ] || ! { command -v "$DSH" >/dev/null 2>&1 && "$DSH" -c ':' >/dev/null 2>&1; }; then
  DSH=$(command -v sh 2>/dev/null)
fi
if [ -z "$DSH" ] || ! { command -v "$DSH" >/dev/null 2>&1 && "$DSH" -c ':' >/dev/null 2>&1; }; then
  echo "找不到 mksh/sh（可用 SI_TEST_SH=... 指定）"; exit 1
fi
"$DSH" -c 'read -t 1 _probe' </dev/null >/dev/null 2>&1
case $? in
  0|1) ;;
  *) echo "需要支持 read -t 的 shell（mksh），当前 $DSH 不支持"; exit 1 ;;
esac

T=${TMPDIR:-/tmp}/si-sandboxlog-test.$$
DATA=$T/data; MOD=$T/mod; TRACE=$T/trace
DPID=""
cleanup() {
  [ -n "$DPID" ] && kill -9 "$DPID" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT INT TERM HUP
mkdir -p "$DATA" "$MOD/scripts" "$MOD/webroot" "$TRACE" || exit 1
printf 'ENABLED=1\nMODE=auto\nPOLL_INTERVAL=10\nMIN_AGE=15\n' > "$DATA/config.conf"
printf 'version=v1.4.2\nversionCode=142\ndescription=x\n' > "$MOD/module.prop"
cp scripts/result.sh "$MOD/scripts/result.sh" || exit 1
cat > "$MOD/scripts/fix-si-mounts.sh" <<'S'
#!/bin/sh
. "$(dirname "$0")/result.sh"
case "$1" in --trim-only) exit 0 ;; esac
# 轮次计数：让每轮报告内容都变化，强制 daemon 重新处理报告；
# com.victim/com.retry/com.na 三行每轮相同，用来验证“按事件去重”。
_n=$(cat "$SI_DATA/.round" 2>/dev/null)
case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
_n=$((_n + 1))
echo "$_n" > "$SI_DATA/.round"
: > "$SI_DATA/.sandbox_report"
echo "gone com.victim pid=16514 uid=99035 ns=mnt:[4026536276] reason=owner isolated=1" >> "$SI_DATA/.sandbox_report"
echo "gone com.retry pid=9 uid=10123 ns=mnt:[4026536010] reason=bindfail isolated=0" >> "$SI_DATA/.sandbox_report"
echo "na com.na pid=55 uid=10421 ns=mnt:[4026536111] reason=no-storage isolated=0" >> "$SI_DATA/.sandbox_report"
if [ "$_n" = 1 ]; then
  echo "gone com.relost pid=7 uid=10555 ns=mnt:[4026536222] reason=missing isolated=0" >> "$SI_DATA/.sandbox_report"
elif [ "$_n" = 2 ]; then
  echo "rebuilt com.relost" >> "$SI_DATA/.sandbox_report"
else
  echo "gone com.relost pid=7 uid=10555 ns=mnt:[4026536222] reason=missing isolated=0" >> "$SI_DATA/.sandbox_report"
fi
# com.heal：第 1、3 轮丢失，第 2 轮从报告里消失（模拟 SI 自愈、没有 rebuilt）：
# 旧签名必须在事件消失的那一轮被清掉，第 3 轮重新记一条。
if [ "$_n" != 2 ]; then
  echo "gone com.heal pid=66 uid=10666 ns=mnt:[4026536333] reason=owner isolated=0" >> "$SI_DATA/.sandbox_report"
fi
# 持续存在的 stale/rollback/overlay/skip 报告行：每轮内容相同，用来验证签名去重
# （报告每轮都被下面的其它事件改动，旧版本会把它们整块重放）。
# com.stale 在第 4 轮从报告消失、第 5 轮重现：验证“事件消失清签名，重现重新记一条”。
if [ "$_n" -ne 4 ]; then
  echo "stale com.stale pid=101 uid=10101 ns=mnt:[4026536444] reason=old-fuse dev=0:286" >> "$SI_DATA/.sandbox_report"
fi
echo "rollback com.rb pid=102 uid=10202 ns=mnt:[4026536555] reason=rollback" >> "$SI_DATA/.sandbox_report"
# F3：identity stale 带 owner=（没有 pid/uid/ns，验证 owner 进入日志且不误加空字段）。
echo "stale com.ident reason=identity owner=com.other" >> "$SI_DATA/.sandbox_report"
# F2/F7 相关字段：overlay 行带 tn=；只在第 1~3 轮存在，第 4 轮起消失，
# 用于验证 status.sandbox_overlay 在事件消失的下一轮复位为 0（RESULT token 同步撤销）。
if [ "$_n" -le 3 ]; then
  echo "overlay com.ovl pid=103 uid=10303 ns=mnt:[4026536666] tn=2" >> "$SI_DATA/.sandbox_report"
fi
echo "skip com.skip" >> "$SI_DATA/.sandbox_report"
# F1 回归：120 条内容不变的持续 stale 事件（pkg 不同、其余字段相同 → 120 个不同签名）。
# 旧版 SAND_LOGGED 只保留最后 100 个签名，最旧 20 个会在下次报告变化时被当成新事件重放。
_i=1
while [ "$_i" -le 120 ]; do
  echo "stale com.bulk$_i pid=777 uid=10777 ns=mnt:[4026536777] reason=old-fuse" >> "$SI_DATA/.sandbox_report"
  _i=$((_i + 1))
done
# 每轮换一行其它事件：报告内容不相同，daemon 才会重新处理（否则整份报告被去重）。
if [ $((_n % 2)) = 1 ]; then
  echo "skip com.alpha" >> "$SI_DATA/.sandbox_report"
else
  echo "skip com.beta" >> "$SI_DATA/.sandbox_report"
fi
# status.json 的 sandbox_* 字段只从 RESULT 的 skipped token 置位：
# stale/rollback 每轮都报（持续状态）；overlay 只在前 3 轮报，第 4 轮起撤销，
# 验证 status.sandbox_overlay 从 1 复位到 0。
_sk=sandbox_stale+rollback
[ "$_n" -le 3 ] && _sk="$_sk+sandbox_overlay"
result_line 0 0 0 0 skipped="$_sk"
S
chmod 755 "$MOD/scripts/fix-si-mounts.sh" "$MOD/scripts/result.sh"

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
wait_rounds() {   # $1=轮次；最多 45s（首轮立即跑，之后每 10s 一轮）
  _i=0
  while [ "$_i" -lt 450 ]; do
    _c=$(cat "$DATA/.round" 2>/dev/null)
    case "$_c" in ''|*[!0-9]*) _c=0 ;; esac
    [ "$_c" -ge "$1" ] && return 0
    sleep 0.1; _i=$((_i + 1))
  done
  return 1
}
count() { grep -c "$1" "$DATA/daemon.log" 2>/dev/null; }

# SI_TRACE 指向没有 kprobe_events 的目录 → 轮询模式，daemon 会正常跑 fix。
SI_DATA=$DATA SI_MOD=$MOD SI_TRACE=$TRACE "$DSH" "$DAEMON" >"$T/daemon.out" 2>&1 &
DPID=$!

if wait_rounds 3; then
  ok "daemon 跑了 3 轮 fix"
else
  bad "daemon 没有跑满 3 轮（$(cat "$DATA/.round" 2>/dev/null)）：$(tail -5 "$T/daemon.out" 2>/dev/null)"
fi
# 等最后一轮的日志落盘（报告处理在 status 写入前）。
sleep 1

n=$(count '沙箱丢失: com.victim')
[ "${n:-0}" = 1 ] && ok "同一事件 3 轮只记一次 com.victim gone（$n）" \
  || bad "com.victim gone 日志重复/缺失（$n 次）：$(grep '沙箱丢失' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱丢失: com.victim (pid=16514 uid=99035 ns=mnt:4026536276 reason=owner isolated=1, 下一轮重试)' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "gone 日志格式：pid/uid/ns/reason/isolated + 标“下一轮重试”" \
  || bad "com.victim gone 格式不对：$(grep '沙箱丢失' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱丢失: com.retry')
[ "${n:-0}" = 1 ] && ok "bindfail 事件 3 轮只记一次（$n）" \
  || bad "bindfail 日志重复/缺失（$n 次）：$(grep 'com.retry' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱丢失: com.retry (pid=9 uid=10123 ns=mnt:4026536010 reason=bindfail isolated=0, 下一轮重试)' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "可重试原因（bindfail）标“下一轮重试”" \
  || bad "bindfail 日志格式不对：$(grep 'com.retry' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱跳过: com.na')
[ "${n:-0}" = 1 ] && ok "na（isolated/无 storage）事件 3 轮只记一次（$n）" \
  || bad "na 日志重复/缺失（$n 次）：$(grep 'com.na' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱跳过: com.na (pid=55 uid=10421 ns=mnt:4026536111 reason=no-storage isolated=0, 跳过)' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "na 日志带 pid/uid/ns/reason 并标“跳过”" \
  || bad "na 日志格式不对：$(grep 'com.na' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱丢失: com.heal')
[ "${n:-0}" = 2 ] && ok "事件中途消失（SI 自愈、无 rebuilt）会清旧签名，再丢重新记（$n）" \
  || bad "事件消失后旧签名没有清掉（$n 次）：$(grep 'com.heal' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱丢失: com.heal (pid=66 uid=10666 ns=mnt:4026536333 reason=owner isolated=0, 下一轮重试)' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "自愈后重新记的 gone 仍是同一格式" \
  || bad "com.heal 日志格式不对：$(grep 'com.heal' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱重建: com.relost')
[ "${n:-0}" = 1 ] && ok "重建成功后记一条 rebuilt（$n）" \
  || bad "rebuilt 日志不对（$n 次）：$(grep 'com.relost' "$DATA/daemon.log" 2>/dev/null)"
n=$(count '沙箱丢失: com.relost')
[ "${n:-0}" = 2 ] && ok "重建后清掉旧签名：再次丢失会重新记一条（$n）" \
  || bad "重建后旧签名没有清掉/重复抑制（$n 次）：$(grep 'com.relost' "$DATA/daemon.log" 2>/dev/null)"
grep -q '沙箱丢失: com.relost (pid=7 uid=10555 ns=mnt:4026536222 reason=missing isolated=0, 下一轮重试)' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "relost 第二次丢失沿用同一事件格式" \
  || bad "relost 日志格式不对：$(grep 'com.relost' "$DATA/daemon.log" 2>/dev/null)"

# stale/rollback/overlay：报告行相同且其它行每轮变化时也只记一次（签名去重）。
n=$(count '沙箱僵死: com.stale')
[ "${n:-0}" = 1 ] && ok "持续 stale 事件跨 3 轮只记一次（不再随报告变化重放）" \
  || bad "stale 日志重复/缺失（$n 次）：$(grep 'com.stale' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱僵死: com.stale (pid=101 uid=10101 ns=mnt:4026536444 reason=old-fuse dev=0:286)（需重启应用）' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "stale 日志文案“沙箱僵死”且带 pid/uid/ns/reason/dev（F3）" \
  || bad "stale 日志格式不对：$(grep 'com.stale' "$DATA/daemon.log" 2>/dev/null)"

# F3：identity stale 的 owner= 必须进入日志（无 pid/uid/ns 时用 ?，不丢字段）。
n=$(count '沙箱僵死: com.ident')
[ "${n:-0}" = 1 ] && ok "identity stale 跨 3 轮只记一次（$n）" \
  || bad "identity stale 日志重复/缺失（$n 次）：$(grep 'com.ident' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱僵死: com.ident (pid=? uid=? ns=? reason=identity owner=com.other)（需重启应用）' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "identity stale 日志带 owner=com.other（F3：identity 的 owner 不再丢）" \
  || bad "identity stale 日志格式不对：$(grep 'com.ident' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱回滚残留: com.rb')
[ "${n:-0}" = 1 ] && ok "持续 rollback 事件跨 3 轮只记一次（$n）" \
  || bad "rollback 日志重复/缺失（$n 次）：$(grep 'com.rb' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱回滚残留: com.rb (pid=102 uid=10202 ns=mnt:4026536555 reason=rollback)（需重启应用）' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "rollback 日志文案“沙箱回滚残留”且带 pid/uid/ns/reason" \
  || bad "rollback 日志格式不对：$(grep 'com.rb' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱叠层: com.ovl')
[ "${n:-0}" = 1 ] && ok "持续 overlay 事件跨 3 轮只记一次（$n）" \
  || bad "overlay 日志重复/缺失（$n 次）：$(grep 'com.ovl' "$DATA/daemon.log" 2>/dev/null)"
grep -qF '沙箱叠层: com.ovl (pid=103 uid=10303 ns=mnt:4026536666 tn=2)（同源多层，功能正常；重启应用后清理）' \
  "$DATA/daemon.log" 2>/dev/null \
  && ok "overlay 日志文案“沙箱叠层”且带 pid/uid/ns/tn" \
  || bad "overlay 日志格式不对：$(grep 'com.ovl' "$DATA/daemon.log" 2>/dev/null)"

n=$(count '沙箱未重建: com.skip')
[ "${n:-0}" = 1 ] && ok "持续 skip 事件跨 3 轮只记一次（$n）" \
  || bad "skip 日志重复/缺失（$n 次）：$(grep 'com.skip' "$DATA/daemon.log" 2>/dev/null)"

# status.json 的 sandbox_* 字段只从 RESULT 的 skipped token 置位（本 stub 每轮都报）。
case "$(cat "$DATA/status.json" 2>/dev/null)" in
  *'"sandbox_stale":1'*) ok "status.sandbox_stale 从 RESULT skipped=sandbox_stale 置位" ;;
  *) bad "status.sandbox_stale 不是 1：$(cat "$DATA/status.json" 2>/dev/null)" ;;
esac
case "$(cat "$DATA/status.json" 2>/dev/null)" in
  *'"sandbox_rollback":1'*) ok "status.sandbox_rollback 从 RESULT skipped=rollback 置位" ;;
  *) bad "status.sandbox_rollback 不是 1：$(cat "$DATA/status.json" 2>/dev/null)" ;;
esac
case "$(cat "$DATA/status.json" 2>/dev/null)" in
  *'"sandbox_overlay":1'*) ok "status.sandbox_overlay 从 RESULT skipped=sandbox_overlay 置位" ;;
  *) bad "status.sandbox_overlay 不是 1：$(cat "$DATA/status.json" 2>/dev/null)" ;;
esac
# 状态字段不能被 na/报告带偏：daemon 只按 RESULT 的 skipped tag 置位。
case "$(cat "$DATA/status.json" 2>/dev/null)" in
  *'"sandbox_skip":0'*) ok "na/skip 报告行不置 status.sandbox_skip（UI 文案保持安全拒绝语义）" ;;
  *) bad "na/skip 把 status.sandbox_skip 带成 1：$(cat "$DATA/status.json" 2>/dev/null)" ;;
esac

# 事件消失一轮（报告里没有 stale）→ 签名清除；下一轮重现 → 重新记一条。
if wait_rounds 4; then
  ok "daemon 跑到第 4 轮（stale 事件从报告消失）"
else
  bad "daemon 没有跑到第 4 轮（$(cat "$DATA/.round" 2>/dev/null)）"
fi
sleep 1
n=$(count '沙箱僵死: com.stale')
[ "${n:-0}" = 1 ] && ok "事件消失的那一轮不补记 stale（旧签名被清）" \
  || bad "事件消失轮次 stale 日志异常（$n 次）：$(grep 'com.stale' "$DATA/daemon.log" 2>/dev/null)"
# overlay 事件在第 4 轮从报告消失：日志不重放（仍 1 条），status 从 1 复位为 0。
n=$(count '沙箱叠层: com.ovl')
[ "${n:-0}" = 1 ] && ok "overlay 事件消失后不重放日志（仍 1 条，$n）" \
  || bad "overlay 事件消失后日志异常（$n 次）：$(grep 'com.ovl' "$DATA/daemon.log" 2>/dev/null)"
case "$(cat "$DATA/status.json" 2>/dev/null)" in
  *'"sandbox_overlay":0'*) ok "status.sandbox_overlay 在事件消失的下一轮复位为 0" ;;
  *) bad "status.sandbox_overlay 没有复位：$(cat "$DATA/status.json" 2>/dev/null)" ;;
esac
# F1：120 条持续 stale 事件在事件消失/重现轮次之后仍必须恰好各 1 条（旧截断会重放）。
n=$(count '沙箱僵死: com.bulk')
[ "${n:-0}" = 120 ] && ok "120 条持续 stale 事件跨 4 轮后总数恰 120（F1 无截断重放）" \
  || bad "120 条持续 stale 日志条数不对（$n 次）：$(grep '沙箱僵死: com.bulk' "$DATA/daemon.log" 2>/dev/null | head -30)"
u=$(grep '沙箱僵死: com.bulk' "$DATA/daemon.log" 2>/dev/null \
  | sed -n 's/.*沙箱僵死: \(com\.bulk[0-9]*\).*/\1/p' | sort -u | wc -l)
[ "${u:-0}" = 120 ] && ok "120 条持续 stale 事件每条恰好 1 条（唯一 pkg 数 $u）" \
  || bad "持续 stale 事件去重不对：唯一 pkg 数 $u / 期望 120"

if wait_rounds 5; then
  ok "daemon 跑到第 5 轮（stale 事件重现）"
else
  bad "daemon 没有跑到第 5 轮（$(cat "$DATA/.round" 2>/dev/null)）"
fi
sleep 1
n=$(count '沙箱僵死: com.stale')
[ "${n:-0}" = 2 ] && ok "事件消失后重现会重新记一条（清签名语义，$n）" \
  || bad "stale 重现没有重新记（$n 次）：$(grep 'com.stale' "$DATA/daemon.log" 2>/dev/null)"
# 第 5 轮后再查一次 F1 总数（第 5 轮报告再次变化，旧截断会继续重放最旧签名）。
n=$(count '沙箱僵死: com.bulk')
[ "${n:-0}" = 120 ] && ok "第 5 轮报告变化后 120 条持续事件仍各 1 条（F1）" \
  || bad "第 5 轮后持续事件被重放（$n 条）：$(grep '沙箱僵死: com.bulk' "$DATA/daemon.log" 2>/dev/null | head -30)"

echo
[ "$fail" = 0 ] && { echo "sandboxlog.test: PASS"; exit 0; }
echo "sandboxlog.test: FAIL"; exit 1

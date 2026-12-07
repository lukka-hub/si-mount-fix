#!/system/bin/sh
# service.sh 启动链回归（v2.2.3：S1/S2/S7）
#
# 覆盖（真实 service.sh + stub supervisor/setsid/sleep/log）：
#  1) supervisor 活着但 eventd 未就绪 → 不写 launch_failed，只写 launch_timeout；
#  2) eventd+supervisor 双失败 → 写一次 launch_failed，并只安排一次自动重试；
#  3) .daemon.lock 的 pid 活着但不是 eventd → 按陈旧锁处理，不算启动成功；
#  4) .daemon.lock 的 boot_id 与本次 boot 不符 → 即使 cmdline 像 eventd 也按陈旧锁；
#  5) 活的 eventd + boot_id 匹配 → 直接判定就绪，不写失败/不安排重试；
#  6) supervisor 的 stderr 追加进 daemon.log（不再丢 /dev/null）；
#  7) 启动上下文（boot/ns/selinux/emulated/fuse）只写一次；
#  8) --retry-launch 双失败时重拉 supervisor、更新 status/module.prop，且只重试一次；
#  9) ENABLED=0 时不写启动失败。
#
# 用法：sh tools/bootchain.test.sh
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1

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

T=${TMPDIR:-/tmp}/si-bootchain-test.$$
MOD=$T/mod; DATA=$T/data; BIN=$T/bin; PIDS_FILE=$T/pids
cleanup() {
  if [ -f "$PIDS_FILE" ]; then
    while read -r _p; do [ -n "$_p" ] && kill -9 "$_p" 2>/dev/null; done < "$PIDS_FILE"
  fi
  rm -rf "$T"
}
trap cleanup EXIT INT TERM HUP
mkdir -p "$MOD/scripts" "$MOD/webroot" "$DATA" "$BIN" || exit 1
cp service.sh "$MOD/service.sh" || exit 1
printf 'version=v2.2.3\nversionCode=2230\ndescription=x\n' > "$MOD/module.prop"
printf 'ENABLED=1\nMODE=auto\nPOLL_INTERVAL=60\nMIN_AGE=15\n' > "$DATA/config.conf"

# sleep：no-op，让 20s 等待和 25s 重试不真的阻塞测试。
printf '#!/bin/sh\nexit 0\n' > "$BIN/sleep"
# log：只记录 logcat 调用，不碰设备。
printf '#!/bin/sh\necho "log $*" >> "$SI_TEST_LOG"\n' > "$BIN/log"
# setsid：默认只记录；SI_TEST_SETSID_EXEC=1 时真执行（用于验证 stderr 重定向）。
cat > "$BIN/setsid" <<'S'
#!/bin/sh
printf '%s\n' "$*" >> "$SI_TEST_SETSID_LOG"
if [ "$SI_TEST_SETSID_EXEC" = 1 ]; then exec "$@"; fi
exit 0
S
printf '#!/bin/sh\nexit 0\n' > "$BIN/nohup"
chmod 755 "$BIN/sleep" "$BIN/log" "$BIN/setsid" "$BIN/nohup" || exit 1

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
cur_boot() {
  _b=""
  [ -r /proc/sys/kernel/random/boot_id ] && read -r _b < /proc/sys/kernel/random/boot_id 2>/dev/null
  printf '%s\n' "$_b"
}
reset_case() {   # 每个用例一个干净的 DATA/状态
  if [ -f "$PIDS_FILE" ]; then
    while read -r _p; do [ -n "$_p" ] && kill -9 "$_p" 2>/dev/null; done < "$PIDS_FILE"
  fi
  : > "$PIDS_FILE"
  rm -rf "$DATA" "$T/log.txt" "$T/setsid.txt" "$T/out"
  mkdir -p "$DATA"
  printf 'ENABLED=1\nMODE=auto\nPOLL_INTERVAL=60\nMIN_AGE=15\n' > "$DATA/config.conf"
  printf 'version=v2.2.3\nversionCode=2230\ndescription=x\n' > "$MOD/module.prop"
  rm -f "$MOD/scripts/supervisor.sh"
}
spawn_sleep() {   # 起一个真进程（cmdline 不含 eventd/supervisor），echo pid
  /bin/sleep 300 >/dev/null 2>&1 </dev/null &
  _pid=$!
  printf '%s\n' "$_pid" >> "$PIDS_FILE"
  printf '%s\n' "$_pid"
}
fake_eventd() {   # cmdline 保持 “sh .../si-mount-eventd.sh”，不能 exec 掉进程名
  _f=$T/fake/si-mount-eventd.sh
  mkdir -p "$T/fake"
  printf '#!/bin/sh\nwhile :; do /bin/sleep 1; done\n' > "$_f"
  chmod 755 "$_f"
  /bin/sh "$_f" >/dev/null 2>&1 </dev/null &
  _pid=$!
  printf '%s\n' "$_pid" >> "$PIDS_FILE"
  printf '%s\n' "$_pid"
}
run_service() {   # 额外参数透传（如 --retry-launch）
  rm -f "$T/out"
  env PATH="$BIN:$PATH" SI_DATA="$DATA" SI_TEST_LOG="$T/log.txt" \
      SI_TEST_SETSID_LOG="$T/setsid.txt" \
      SI_TEST_SETSID_EXEC="${SI_TEST_SETSID_EXEC:-0}" \
      "$TEST_SH" "$MOD/service.sh" "$@" > "$T/out" 2>&1
  _rc=$?
  SI_TEST_SETSID_EXEC=0
  return $_rc
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
dlog() { cat "$DATA/daemon.log" 2>/dev/null; }

# ---------- 1) supervisor 活着、eventd 未就绪：不写 launch_failed ----------
reset_case
sp=$(spawn_sleep); echo "$sp" > "$DATA/.supervisor.pid"
run_service; rc=$?
[ "$rc" = 0 ] && ok "supervisor 存活场景 exit 0" || bad "exit=$rc"
[ ! -f "$DATA/status.json" ] && ok "eventd 慢启动不写 status.json（不覆盖面板）" \
  || bad "eventd 慢启动却写了 status.json：$(cat "$DATA/status.json" 2>/dev/null)"
has "$(dlog)" "supervisor=$sp 存活" && ok "daemon.log 记录 launch_timeout（supervisor 存活）" \
  || bad "daemon.log 没有 launch_timeout：$(dlog)"
grep -q 'daemon launch failed' "$T/log.txt" 2>/dev/null \
  && bad "仍写了 launch_failed" || ok "不写 launch_failed"
has "$(dlog)" "25s 后自动重试一次" && bad "supervisor 存活仍安排重试" \
  || ok "supervisor 存活时不安排重试"
has "$(grep '^description=' "$MOD/module.prop" 2>/dev/null)" "启动中" \
  && ok "module.prop 保持“启动中”" || bad "module.prop 被覆盖：$(grep '^description=' "$MOD/module.prop" 2>/dev/null)"
grep -q 'service.sh start' "$T/log.txt" 2>/dev/null \
  && ok "保留 logcat 的 service.sh start（KSU 是否执行判据）" \
  || bad "logcat 缺少 service.sh start：$(cat "$T/log.txt" 2>/dev/null)"

# ---------- 7) S7 启动上下文只写一次 ----------
n=$(grep -c 'service.sh start boot_completed=' "$DATA/daemon.log" 2>/dev/null)
[ "${n:-0}" = 1 ] && ok "启动上下文只写一次（$n 行）" || bad "启动上下文行数异常（$n）"
ctx=$(grep -A1 'service.sh start boot_completed=' "$DATA/daemon.log" 2>/dev/null)
has "$ctx" "ns_same=" && has "$ctx" "fuse_host=" && has "$ctx" "selinux=" \
  && ok "启动上下文含 ns_same/fuse_host/selinux" || bad "启动上下文字段缺失：$ctx"

# ---------- 2) 双失败：写 launch_failed 且只安排一次重试 ----------
reset_case
run_service; rc=$?
[ "$rc" = 0 ] && ok "双失败场景 exit 0（不阻塞开机）" || bad "双失败 exit=$rc"
grep -q '"reason":"launch_failed"' "$DATA/status.json" 2>/dev/null \
  && ok "双失败写 launch_failed status" || bad "双失败没写 launch_failed：$(cat "$DATA/status.json" 2>/dev/null)"
n=$(grep -c '"reason":"launch_failed"' "$DATA/status.json" 2>/dev/null)
[ "${n:-0}" = 1 ] && ok "launch_failed 只写一次" || bad "launch_failed 重复（$n）"
n=$(grep -c -- '--retry-launch' "$T/setsid.txt" 2>/dev/null)
[ "${n:-0}" = 1 ] && ok "只安排一次自动重试（setsid 记录 $n 次）" \
  || bad "自动重试次数不对（$n）：$(cat "$T/setsid.txt" 2>/dev/null)"
has "$(dlog)" "25s 后自动重试一次" && ok "daemon.log 记录自动重试" || bad "daemon.log 没记录重试：$(dlog)"

# ---------- 3) 陈旧锁：pid 活着但不是 eventd ----------
reset_case
sp=$(spawn_sleep); echo "$sp" > "$DATA/.supervisor.pid"
op=$(spawn_sleep); mkdir -p "$DATA/.daemon.lock"; echo "$op" > "$DATA/.daemon.lock/pid"
cur_boot > "$DATA/.daemon.lock/boot_id"
run_service
has "$(dlog)" "按陈旧锁处理" && ok "cmdline 不是 eventd → 按陈旧锁处理" \
  || bad "陈旧锁没有识别：$(dlog)"
grep -q '"reason":"launch_failed"' "$DATA/status.json" 2>/dev/null \
  && bad "supervisor 存活却写 launch_failed" || ok "陈旧锁 + supervisor 存活不写 launch_failed"

# ---------- 4) 陈旧锁：boot_id 不符（cmdline 像 eventd 也不算活） ----------
cb=$(cur_boot)
if [ -n "$cb" ]; then
  reset_case
  sp=$(spawn_sleep); echo "$sp" > "$DATA/.supervisor.pid"
  ep=$(fake_eventd); mkdir -p "$DATA/.daemon.lock"
  echo "$ep" > "$DATA/.daemon.lock/pid"
  echo "00000000-0000-0000-0000-000000000000" > "$DATA/.daemon.lock/boot_id"
  run_service
  has "$(dlog)" "按陈旧锁处理" && ok "boot_id 不符 → 按陈旧锁处理" \
    || bad "boot_id 不符没有识别为陈旧锁：$(dlog)"
  grep -q 'daemon ready' "$T/log.txt" 2>/dev/null \
    && bad "boot_id 不符仍判定就绪" || ok "boot_id 不符不判定就绪"
else
  echo "  skip boot_id 不可读，跳过跨 boot 陈旧锁用例"
fi

# ---------- 5) 活 eventd + boot_id 匹配：直接就绪 ----------
reset_case
sp=$(spawn_sleep); echo "$sp" > "$DATA/.supervisor.pid"
ep=$(fake_eventd); mkdir -p "$DATA/.daemon.lock"
echo "$ep" > "$DATA/.daemon.lock/pid"
cur_boot > "$DATA/.daemon.lock/boot_id"
run_service
grep -q "daemon ready (eventd pid=$ep)" "$T/log.txt" 2>/dev/null \
  && ok "活 eventd 判定就绪" || bad "活 eventd 没有判定就绪：$(cat "$T/log.txt" 2>/dev/null) $(dlog)"
[ ! -f "$DATA/status.json" ] && ok "就绪路径不写兜底 status.json" \
  || bad "就绪路径写了 status.json：$(cat "$DATA/status.json" 2>/dev/null)"
grep -q 'daemon launch failed' "$T/log.txt" 2>/dev/null \
  && bad "就绪路径仍写 launch_failed" || ok "就绪路径不写 launch_failed"

# ---------- 6) supervisor stderr 追加到 daemon.log ----------
reset_case
cat > "$MOD/scripts/supervisor.sh" <<'S'
#!/bin/sh
echo "supervisor stderr probe" >&2
echo $$ > "$SI_DATA/.supervisor.pid"
exit 0
S
chmod 755 "$MOD/scripts/supervisor.sh"
SI_TEST_SETSID_EXEC=1
run_service
SI_TEST_SETSID_EXEC=0
sleep 0.5
has "$(dlog)" "supervisor stderr probe" && ok "supervisor stderr 进入 daemon.log（不丢 /dev/null）" \
  || bad "supervisor stderr 丢失：$(dlog)"

# ---------- 8) --retry-launch：重拉 supervisor 并更新状态，只重试一次 ----------
reset_case
run_service --retry-launch
has "$(cat "$T/setsid.txt" 2>/dev/null)" "supervisor.sh" && ok "重试模式重新拉起 supervisor" \
  || bad "重试模式没有拉起 supervisor：$(cat "$T/setsid.txt" 2>/dev/null)"
has "$(grep '^description=' "$MOD/module.prop" 2>/dev/null)" "自动重试未恢复" \
  && ok "重试失败后 module.prop 更新为最终失败" \
  || bad "重试后 module.prop 没更新：$(grep '^description=' "$MOD/module.prop" 2>/dev/null)"
grep -q '"reason":"launch_failed"' "$DATA/status.json" 2>/dev/null \
  && ok "重试失败后 status 恢复 launch_failed" \
  || bad "重试失败后 status 不对：$(cat "$DATA/status.json" 2>/dev/null)"
n=$(grep -c -- '--retry-launch' "$T/setsid.txt" 2>/dev/null)
[ "${n:-0}" = 0 ] && ok "重试模式不再安排第二次重试（一次性）" \
  || bad "重试模式递归安排了重试（$n）"

# ---------- 9) ENABLED=0 不写启动失败 ----------
reset_case
printf 'ENABLED=0\nMODE=auto\nPOLL_INTERVAL=60\nMIN_AGE=15\n' > "$DATA/config.conf"
run_service
[ ! -f "$DATA/status.json" ] && ok "ENABLED=0 不写 launch_failed" \
  || bad "ENABLED=0 仍写 status.json：$(cat "$DATA/status.json" 2>/dev/null)"
has "$(dlog)" "配置已停用" && ok "daemon.log 记录配置已停用" || bad "没有停用日志：$(dlog)"

echo
[ "$fail" = 0 ] && { echo "bootchain.test: PASS"; exit 0; }
echo "bootchain.test: FAIL"; exit 1

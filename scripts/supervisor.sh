#!/system/bin/sh
# 监督循环：每 3 秒检测 eventd；退出后 5 秒重启（连续 60 秒内失败则 5/10/20/30
# 秒指数退避，避免快速崩溃循环）；ENABLED=0 时让守护写 off/disabled 再睡 1 小时。
# 看门狗：status.json 15 分钟没更新就 kill -9，否则会永久占着单实例锁；pid 文件供 restart 定位。
case "$0" in */*) D=${0%/*};; *) D=.;; esac
DATA=${SI_DATA:-/data/adb/si-mount-fix}
echo $$ > "$DATA/.supervisor.pid" 2>/dev/null
_cleanup_pid() {
  if [ "$(cat "$DATA/.supervisor.pid" 2>/dev/null)" = "$$" ]; then
    rm -f "$DATA/.supervisor.pid" 2>/dev/null
  fi
}
trap '_cleanup_pid' EXIT
trap '_cleanup_pid; exit 0' INT TERM HUP

fail=0          # 连续短命退出次数（eventd 存活 <60s 才算，正常长跑后清零）
while true; do
  en=$(grep -m 1 -E '^[[:space:]]*ENABLED[[:space:]]*=' "$DATA/config.conf" 2>/dev/null \
       | cut -d= -f2- | sed 's/#.*//' | tr -d ' \r' | tr 'A-Z' 'a-z')
  case "$en" in
    0|false|no|off) en=0 ;;
  esac
  if [ "$en" = "0" ]; then
    sh "$D/si-mount-eventd.sh"          # 只会写一次 off/disabled 然后立刻退出
    sleep 3600
    continue
  fi

  _start=$(date +%s)
  sh "$D/si-mount-eventd.sh" &
  dpid=$!
  _next_wd=$(( _start + 30 ))
  # 3 秒检测粒度：eventd 退出后最多 3 秒就能发现，而不是旧版 30 秒。
  while kill -0 "$dpid" 2>/dev/null; do
    sleep 3
    now=$(date +%s)
    # 看门狗独立 30 秒节流，避免每 3 秒读一次 status.json。
    if [ "$now" -ge "$_next_wd" ]; then
      _next_wd=$(( now + 30 ))
      sts=$(sed -n 's/.*"ts":\([0-9]*\).*/\1/p' "$DATA/status.json" 2>/dev/null | head -1)
      if [ -n "$sts" ] && [ $((now - sts)) -gt 900 ]; then
        log -t si-mount-fix "watchdog: status ${now-sts}s 未更新，重启守护"
        echo "[$(date '+%m-%d %H:%M:%S')] watchdog: status $((now - sts))s 未更新，重启守护" >> "$DATA/daemon.log" 2>/dev/null
        kill -9 "$dpid" 2>/dev/null
        break
      fi
    fi
  done
  wait "$dpid" 2>/dev/null

  # 正常长跑（>60s）后退出：立即按 5 秒重启；连续短命才退避到 30 秒。
  _life=$(( $(date +%s) - _start ))
  if [ "$_life" -lt 60 ]; then
    case "$fail" in
      0) _delay=5 ;;
      1) _delay=10 ;;
      2) _delay=20 ;;
      *) _delay=30 ;;
    esac
    [ "$fail" -lt 3 ] && fail=$((fail + 1))
    echo "[$(date '+%m-%d %H:%M:%S')] supervisor: eventd 存活 ${_life}s 后退出（连续第 $fail 次），${_delay}s 后重启" >> "$DATA/daemon.log" 2>/dev/null
    sleep "$_delay"
  else
    fail=0
    sleep 5
  fi
done

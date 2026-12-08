#!/system/bin/sh
case "$0" in */*) MODDIR=${0%/*};; *) MODDIR=.;; esac
DATA=${SI_DATA:-/data/adb/si-mount-fix}
export SI_DATA="$DATA"
export SI_MOD="${SI_MOD:-$MODDIR}"
# 测试钩子不能从宿主机漏进生产守护（SI_PROC 会架空身份/层保护）。
unset SI_TEST SI_PROC SI_TRACE SI_FUSE_WAIT SI_PIPE_BUSY_SLEEP SI_CONF \
      SI_TEST_DATA SI_TEST_SRC SI_TEST_NOW SI_UPTIME \
      SI_BLIND_EVERY SI_BLIND_MIN_HITS SI_BLIND_QUIET \
      SI_FUSE_GRACE SI_FUSE_BACKOFF_MAX SI_FUSE_RETRY
mkdir -p "$DATA" 2>/dev/null

# 用 -s：存在但为空的 config.conf 会让面板显示“配置为空”，必须补默认值。
if [ ! -s "$DATA/config.conf" ]; then
  cat > "$DATA/config.conf" <<'EOF'
ENABLED=1
MODE=auto
POLL_INTERVAL=60
MIN_AGE=15
EOF
fi
chmod 600 "$DATA/config.conf" 2>/dev/null

PROP="$MODDIR/module.prop"
# supervisor/eventd 的 stdout/stderr 都追加到这里：早期失败（setsid/nohup/exec
# 被 SELinux 拒绝、脚本不可执行）也必须留下证据，不能再丢 /dev/null。
LOGF=$DATA/daemon.log
if ! : >> "$LOGF" 2>/dev/null; then LOGF=/dev/null; fi
WAIT_MAX=20          # 启动后最多等 20s（旧版 6s 会在慢启动时误写 launch_failed）
RETRY_DELAY=25       # launch_failed 后只安排一次约 25s 的自动重试（不阻塞开机）
RETRY_WAIT=8         # 重试拉起后观察 8s，仍无 eventd 才恢复 launch_failed 状态

# pid 与 cmdline 判活：/proc/<pid> 存在不代表还是那个进程（PID 会被复用）。
pid_alive() {
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  [ -d "/proc/$1" ] 2>/dev/null
}
pid_cmd_has() {   # $1=pid $2=cmdline 中的固定片段（case 匹配，不当正则）
  pid_alive "${1:-}" || return 1
  _pc=$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)
  case "$_pc" in
    *"$2"*) return 0 ;;
  esac
  return 1
}

BOOT_ID=""
if [ -r /proc/sys/kernel/random/boot_id ]; then
  read -r BOOT_ID < /proc/sys/kernel/random/boot_id 2>/dev/null
fi
case "$BOOT_ID" in ''|*[!A-Za-z0-9_.-]*) BOOT_ID=0 ;; esac

EV_PID=""; SUP_PID=""
supervisor_state() {   # 0=supervisor 活着；1=不存在
  SUP_PID=""
  _sp=$(cat "$DATA/.supervisor.pid" 2>/dev/null)
  pid_alive "$_sp" || return 1
  SUP_PID=$_sp
  return 0
}
eventd_state() {       # 0=活的 eventd；1=无锁/无 pid；2=pid 不是 eventd（陈旧锁）
  EV_PID=""
  _ep=$(cat "$DATA/.daemon.lock/pid" 2>/dev/null)
  case "$_ep" in ''|*[!0-9]*) return 1 ;; esac
  pid_alive "$_ep" || return 1
  EV_PID=$_ep
  # S2：只看 /proc/<pid> 会把“上次 boot 残留、pid 被无关进程复用”当成功；
  # cmdline 不匹配就按陈旧锁处理（eventd 自己也会清掉它）。
  pid_cmd_has "$_ep" 'si-mount-eventd.sh' || return 2
  _eb=$(cat "$DATA/.daemon.lock/boot_id" 2>/dev/null)
  if [ "$BOOT_ID" != 0 ] && [ -n "$_eb" ] && [ "$_eb" != "$BOOT_ID" ]; then
    return 2
  fi
  return 0
}
config_enabled() {     # 0=启用；1=显式停用（停用时 eventd 正常退出，不能写启动失败）
  _en=$(grep -m 1 -E '^[[:space:]]*ENABLED[[:space:]]*=' "$DATA/config.conf" 2>/dev/null \
        | cut -d= -f2- | sed 's/#.*//' | tr -d ' \r' | tr 'A-Z' 'a-z')
  case "$_en" in
    0|false|no|off) return 1 ;;
  esac
  return 0
}

# S7：启动上下文只写一次，供现场区分“没执行/命名空间旧/SELinux 拒绝/FUSE 未就绪”。
write_boot_context() {
  _t=$(date '+%m-%d %H:%M:%S' 2>/dev/null)
  _boot=$(getprop sys.boot_completed 2>/dev/null)
  [ -n "$_boot" ] || _boot='?'
  _ce=$(getprop sys.user.0.ce_available 2>/dev/null)
  [ -n "$_ce" ] || _ce='?'
  _up=""
  if [ -r /proc/uptime ]; then read -r _up _ < /proc/uptime 2>/dev/null; fi
  _up=${_up%%.*}
  case "$_up" in ''|*[!0-9]*) _up='?' ;; esac
  _dom=$(cat /proc/self/attr/current 2>/dev/null)
  [ -n "$_dom" ] || _dom='?'
  _ns_raw=$(readlink /proc/self/ns/mnt 2>/dev/null)
  _ns1_raw=$(readlink /proc/1/ns/mnt 2>/dev/null)
  _same='?'
  if [ -n "$_ns_raw" ] && [ -n "$_ns1_raw" ]; then
    if [ "$_ns_raw" = "$_ns1_raw" ]; then _same=yes; else _same=no; fi
  fi
  _ns=${_ns_raw:-?}
  _ns1=${_ns1_raw:-?}
  _emu=no
  if [ -d /mnt/user/0/emulated ] || [ -L /mnt/user/0/emulated ]; then _emu=yes; fi
  _fhost=$(awk '$5=="/mnt/user/0/emulated"{print $3; exit}' /proc/1/mountinfo 2>/dev/null)
  [ -n "$_fhost" ] || _fhost='?'
  _fself=$(awk '$5=="/mnt/user/0/emulated"{print $3; exit}' /proc/self/mountinfo 2>/dev/null)
  [ -n "$_fself" ] || _fself='?'
  {
    printf '[%s] service.sh start boot_completed=%s ce=%s uptime=%s\n' \
      "$_t" "$_boot" "$_ce" "$_up"
    printf '  selinux=%s ns_self=%s ns_init=%s ns_same=%s emulated=%s fuse_host=%s fuse_self=%s\n' \
      "$_dom" "$_ns" "${_ns1:-?}" "$_same" "$_emu" "$_fhost" "$_fself"
  } >> "$LOGF" 2>/dev/null
}

set_prop_desc() {   # $1=状态前缀（时间与后缀由本函数补齐）
  [ -f "$PROP" ] || return 0
  _d="$1 · $(date '+%m-%d %H:%M') ｜存储空间隔离挂载自愈，只补挂载不改配置"
  awk -v d="$_d" 'BEGIN{done=0} /^description=/{print "description=" d; done=1; next} {print} END{if(!done)print "description=" d}' \
    "$PROP" > "$PROP.tmp.$$" 2>/dev/null && mv -f "$PROP.tmp.$$" "$PROP" 2>/dev/null
}

write_fallback() {   # $1=mode $2=reason $3=reason_text $4=description 前缀
  ts=$(date +%s)
  ver=$(sed -n 's/^version=v//p' "$PROP" 2>/dev/null | head -1)
  [ -n "$ver" ] || ver="?"
  # 兜底状态也要满足面板契约：churn/blind 字段齐全，快照带 config（与守护正常路径一致）
  st="{\"mode\":\"$1\",\"reason\":\"$2\",\"reason_text\":\"$3\",\"pid\":0,\"since\":$ts,\"last_event\":0,\"last_check\":0,\"last_fix\":0,\"last_fixed\":0,\"total_fixed\":0,\"interval\":60,\"min_age\":15,\"procs\":0,\"tracefs\":\"\",\"churn\":0,\"blind\":0,\"blind_since\":0,\"version\":\"$ver\",\"ts\":$ts}"
  printf '%s\n' "$st" > "$DATA/status.json" 2>/dev/null
  if [ -d "$MODDIR/webroot" ]; then
    printf 'window.__SI_SNAPSHOT__={"v":1,"ts":%s,"version":"%s","config":{"enabled":1,"mode":"auto","interval":60,"min_age":15},"status":%s,"log":["%s"]};\n' \
      "$ts" "$ver" "$st" "$3" > "$MODDIR/webroot/snapshot.js.tmp.$$" 2>/dev/null && \
      mv -f "$MODDIR/webroot/snapshot.js.tmp.$$" "$MODDIR/webroot/snapshot.js" 2>/dev/null
  fi
  set_prop_desc "$4"
}

start_supervisor() {
  # 追加写 daemon.log：supervisor 以及它拉起的 eventd 的 stdout/stderr 都可追踪。
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/scripts/supervisor.sh" >>"$LOGF" 2>&1 </dev/null &
  else
    nohup sh "$MODDIR/scripts/supervisor.sh" >>"$LOGF" 2>&1 </dev/null &
  fi
}

schedule_retry() {
  [ -r "$MODDIR/service.sh" ] || return 0
  echo "[$(date '+%m-%d %H:%M:%S')] service.sh: ${RETRY_DELAY}s 后自动重试一次" >> "$LOGF" 2>/dev/null
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/service.sh" --retry-launch >>"$LOGF" 2>&1 </dev/null &
  else
    nohup sh "$MODDIR/service.sh" --retry-launch >>"$LOGF" 2>&1 </dev/null &
  fi
}

# ---------------------------------------------------------------------------
# 一次性自愈：service.sh 在 launch_failed 后把自己以 --retry-launch 拉起，
# 先确认仍然双失败、配置仍启用，再清陈旧锁并重启 supervisor；只重试一次。
# ---------------------------------------------------------------------------
if [ "${1:-}" = "--retry-launch" ]; then
  sleep "$RETRY_DELAY"
  supervisor_state; _sp=$?
  eventd_state; _ev=$?
  if [ "$_sp" = 0 ] || [ "$_ev" = 0 ]; then
    echo "[$(date '+%m-%d %H:%M:%S')] service.sh retry: supervisor/eventd 已在，跳过重试" >> "$LOGF" 2>/dev/null
    exit 0
  fi
  if ! config_enabled; then
    echo "[$(date '+%m-%d %H:%M:%S')] service.sh retry: 配置已停用，不再拉起" >> "$LOGF" 2>/dev/null
    exit 0
  fi
  echo "[$(date '+%m-%d %H:%M:%S')] service.sh retry: 双失败，重新拉起 supervisor" >> "$LOGF" 2>/dev/null
  log -t si-mount-fix "service.sh retry: relaunch supervisor"
  rm -rf "$DATA/.daemon.lock" 2>/dev/null
  write_fallback starting boot "启动中" "已守护 · 自动重试启动中"
  start_supervisor
  i=0
  while [ "$i" -lt "$RETRY_WAIT" ]; do
    sleep 1
    eventd_state && exit 0
    i=$((i+1))
  done
  supervisor_state
  if [ "$?" = 0 ]; then
    echo "[$(date '+%m-%d %H:%M:%S')] service.sh retry: supervisor=$SUP_PID 存活，eventd 仍在重启，不写启动失败" >> "$LOGF" 2>/dev/null
    log -t si-mount-fix "daemon retry timeout (supervisor alive)"
    exit 0
  fi
  write_fallback off launch_failed "守护进程启动失败，请查看 daemon.log" "未守护 · 启动失败（自动重试未恢复）"
  log -t si-mount-fix "daemon launch failed after retry"
  exit 0
fi

# logcat 这行是现场判断“KSU 到底有没有执行 service.sh”的入口，必须保留（S7 另写 daemon.log）。
log -t si-mount-fix "service.sh start"
write_boot_context
# 多开支持（实验性）：开机后台对齐 SI 核心补丁；失败只记日志，不阻塞守护启动。
if [ -r "$MODDIR/scripts/si-multiapp.sh" ]; then
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/scripts/si-multiapp.sh" ensure --boot >>"$DATA/multiapp.log" 2>&1 </dev/null &
  else
    nohup sh "$MODDIR/scripts/si-multiapp.sh" ensure --boot >>"$DATA/multiapp.log" 2>&1 </dev/null &
  fi
fi
set_prop_desc "已守护 · 启动中"
start_supervisor

# 等待 eventd 就绪：最多 WAIT_MAX 秒；supervisor 也不在就提前结束等待。
i=0; ev=1; sp=1; stale_logged=0; sp_miss=0
while [ "$i" -lt "$WAIT_MAX" ]; do
  sleep 1
  supervisor_state; sp=$?
  eventd_state; ev=$?
  [ "$ev" = 0 ] && break
  if [ "$ev" = 2 ] && [ "$stale_logged" = 0 ]; then
    stale_logged=1
    echo "[$(date '+%m-%d %H:%M:%S')] service.sh: .daemon.lock pid=${EV_PID:-?} 不是 eventd 或 boot_id 不符，按陈旧锁处理" >> "$LOGF" 2>/dev/null
  fi
  # supervisor 慢启动（写 pid 前）不能立刻判失败：连续 3 轮都没看到 supervisor 才提前结束等待。
  if [ "$sp" = 0 ]; then sp_miss=0; else sp_miss=$((sp_miss + 1)); fi
  [ "$sp_miss" -lt 3 ] || break
  i=$((i+1))
done

if [ "$ev" = 0 ]; then
  log -t si-mount-fix "daemon ready (eventd pid=$EV_PID)"
  exit 0
fi
if [ "$sp" = 0 ]; then
  # supervisor 活着时 eventd 慢启动/正在重启是正常路径：只记日志，不覆盖面板状态。
  echo "[$(date '+%m-%d %H:%M:%S')] service.sh: 等待 ${i}s eventd 仍未就绪（supervisor=$SUP_PID 存活），不覆盖状态" >> "$LOGF" 2>/dev/null
  log -t si-mount-fix "daemon launch timeout (supervisor alive)"
  exit 0
fi
if ! config_enabled; then
  echo "[$(date '+%m-%d %H:%M:%S')] service.sh: 配置已停用，不写启动失败" >> "$LOGF" 2>/dev/null
  exit 0
fi

# 守护可能正常地立刻退出（ENABLED=0），用 status.json 的 ts 判断是否刚写过状态，别误判启动失败。
sts=$(sed -n 's/.*"ts":\([0-9]*\).*/\1/p' "$DATA/status.json" 2>/dev/null | head -1)
now=$(date +%s)
fresh=0
if [ -n "$sts" ] && [ "$sts" -ge $((now - 15)) ] 2>/dev/null; then fresh=1; fi
if [ "$fresh" = "1" ]; then
  echo "[$(date '+%m-%d %H:%M:%S')] service.sh: status 刚更新过，不写启动失败" >> "$LOGF" 2>/dev/null
  exit 0
fi

# 只有 eventd 与 supervisor 都不在、配置启用且状态不新鲜时才写 launch_failed。
write_fallback off launch_failed "守护进程启动失败，请查看 daemon.log" "未守护 · 启动失败"
log -t si-mount-fix "daemon launch failed"
schedule_retry
exit 0

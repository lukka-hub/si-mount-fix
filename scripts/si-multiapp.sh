#!/system/bin/sh
# si-multiapp.sh — 实验性：为多开/分身应用提供 SI 隔离支持（灰度，默认关闭）。
#
# 背景（只做事实描述）：
#   - 部分多开/分身实现把「分身进程」放在独立用户下，但该进程看到的存储根仍是
#     /storage/emulated/0。SI 默认按 uid 推算用户号，把沙箱挂在 /storage/emulated/<用户>，
#     分身进程读不到这个挂载点，等于没有隔离。
#   - 较新系统上 IUserManager 的多参 getUsers 被移除，SI 服务端列不出分身用户，
#     分身应用不会出现在 SI 应用列表里。
#
# 做法（两个 SI 核心文件，都只改极少量字节，先备份、可还原）：
#   - server-v<ver>.dex：把「用多参 getUsers」分支的门槛字节改掉，走单参 getUsers，
#     让分身用户出现在列表里（只在 SDK 37+ 需要；更早系统保留原文件不动）。
#   - daemon-v<ver>：在挂载目标路径拼装处加一条条件判断，只有「用户号为 999」时才把
#     挂载目标改为 /storage/emulated/0；其它用户（含机主）行为保持不变。
#   - 两个文件打补丁后 chattr +i，避免 SI 开机自检时被覆盖；开机时 ensure 会再对齐一次。
#
# 安全边界：
#   - 只支持已适配的 SI 版本（版本号白名单 + 文件大小/sha256 精确匹配；任一不符就拒绝，
#     已开启的设备在开机时自动关闭并尽量还原原版文件）。
#   - 只支持「除 0（机主）与分身用户 999 外没有其它用户」的设备；检测到工作资料/其它
#     用户时拒绝开启，并在开机 ensure 时自动关闭。
#   - 不改 SI 配置、不改 main.dex、不联网；关闭开关会恢复原版文件并重启 SI。
#
# 用法：
#   sh si-multiapp.sh check            只读，输出 KEY=VALUE
#   sh si-multiapp.sh apply            开启：门禁 -> 备份 -> 打补丁 -> 重启 SI -> 复检
#   sh si-multiapp.sh restore          关闭：还原 -> 重启 SI -> 复检
#   sh si-multiapp.sh restore --force  当前文件未知但备份有效时，用备份整份恢复
#   sh si-multiapp.sh disable [--force] 内部/卸载用：还原后不要求 SI 复检（幂等）
#   sh si-multiapp.sh ensure [--boot]  开机对齐：等 boot_completed 后幂等修正/自动关闭
#   sh si-multiapp.sh status           给人看的一行状态
#
# 输出（check 一定有；apply/restore/disable 动作后同样输出状态键）：
#   MULTIAPP_STATE=off|on|partial|unsupported
#   MULTIAPP_APPLIED=0|1
#   MULTIAPP_SDK=<数字>
#   MULTIAPP_SI_VERSION=<数字>
#   MULTIAPP_SERVER=original|patched|unknown|n/a
#   MULTIAPP_DAEMON=original|patched|unknown
#   MULTIAPP_RUNTIME=current|stale|down|unknown
#   MULTIAPP_SERVER_PATCH_NEEDED=0|1
#   MULTIAPP_USERS=<逗号分隔用户列表|unknown>
#   MULTIAPP_MSG=<原因或提示>
#   MULTIAPP_RESULT=ok|fail|busy（apply/restore/disable 才有）
# 退出码：0 成功 / 1 失败 / 2 被锁或用法错误。
LC_ALL=C
export LC_ALL

case "$0" in */*) D=${0%/*} ;; *) D=. ;; esac
MODDIR=${SI_MOD:-$D/..}
DATA=${SI_DATA:-/data/adb/si-mount-fix}

SI_DIR=/data/adb/storage-isolation
SI_BIN=$SI_DIR/bin
SI_ZM=/data/adb/modules/zygisk-storage-isolation
OWN_PROP=$MODDIR/module.prop
SI_MODULE_PROP=$SI_ZM/module.prop

MARKER=$DATA/multiapp.state
BACKUP_DIR=$DATA/multiapp-backup
LOCKDIR=$DATA/.si-multiapp.lock
LOG=$DATA/multiapp.log

# ---- 已知版本的原始 / 补丁后文件标识（只认这两组）-----------------------------
# server-v<ver>.dex（SI 服务端 dex，版本 355）
SERVER_SIZE=331520
SERVER_ORIG_SHA=c410e8924da1a08f8fe05d8e5d36cae5eb1cb6a192bca219f9b940471db08d7a
SERVER_PATCH_SHA=d8bfa302bf9a29f3fac63ceecc1c8c71c01b7a29d311610d0a37f4f5182c9abb
# 改动：dex 内容 1 字节（多参 getUsers 分支门槛 30 -> 255，走单参 getUsers）
# + dex 头部的 checksum/signature（改动后同步重算，保持文件自洽）。
SERVER_BODY_OFF=194360
SERVER_FWD_BODY='\377'
SERVER_REV_BODY='\036'
SERVER_FWD_HDR='\120\374\162\204\307\016\234\225\142\120\167\134\206\266\175\231\074\227\044\053\227\116\025\323'
SERVER_REV_HDR='\205\375\174\056\032\071\235\260\104\021\255\263\126\317\263\372\153\346\115\375\103\256\166\271'

# daemon-v<ver>（SI 原生守护，版本 355）
DAEMON_SIZE=374336
DAEMON_ORIG_SHA=ce07241dfd81e4e3617256574af65117c44d7966d24892623176397e2b9db206
DAEMON_PATCH_SHA=4edcab473f737977503e1d218b462cb294860ffcee507176e7910481e2348c0d
# 改动：把「挂载目标路径里的用户号」改成条件值：
#   原指令 ldr w4,[sp,#0x20]  ->  b <代码洞>
#   代码洞（复用不会执行的 PLT0 前 16 字节，BIND_NOW 下不可达）：
#     ldr w4,[sp,#0x20]; cmp w4,#999; csel w4,wzr,w4,eq; b 回原处
DAEMON_BR_OFF=27828
DAEMON_CAVE_OFF=37120
DAEMON_FWD_BR='\023\011\000\024'
DAEMON_FWD_CAVE='\344\043\100\271\237\234\017\161\344\003\204\032\353\366\377\027'
DAEMON_REV_BR='\344\043\100\271'
DAEMON_REV_CAVE='\360\173\277\251\020\000\000\260\021\336\104\371\020\342\046\221'

# 已适配的 SI 服务端/守护版本（只认这些；SI 升级后自动关闭）
ADAPTED_SI_VERSION=355
CLONE_USER_ID=999
BOOT_WAIT_MAX=120

# ---- 测试钩子（只在 SI_TEST=1 时生效）----------------------------------------
if [ "$SI_TEST" = 1 ]; then
  [ -n "${SI_MULTIAPP_DATA:-}" ] && DATA=$SI_MULTIAPP_DATA
  [ -n "${SI_MULTIAPP_SI_DIR:-}" ] && SI_DIR=$SI_MULTIAPP_SI_DIR
  [ -n "${SI_MULTIAPP_SI_BIN:-}" ] && SI_BIN=$SI_MULTIAPP_SI_BIN
  [ -n "${SI_MULTIAPP_ZM:-}" ] && SI_ZM=$SI_MULTIAPP_ZM
  [ -n "${SI_MULTIAPP_OWN_PROP:-}" ] && OWN_PROP=$SI_MULTIAPP_OWN_PROP
  [ -n "${SI_MULTIAPP_SI_MODULE_PROP:-}" ] && SI_MODULE_PROP=$SI_MULTIAPP_SI_MODULE_PROP
  [ -n "${SI_MULTIAPP_LOG:-}" ] && LOG=$SI_MULTIAPP_LOG
  MARKER=$DATA/multiapp.state
  BACKUP_DIR=$DATA/multiapp-backup
  LOCKDIR=$DATA/.si-multiapp.lock
  # 小样本扮演真实文件：覆盖大小/哈希/偏移/补丁字节，便于宿主机单测。
  [ -n "${SI_MULTIAPP_SERVER_SIZE:-}" ] && SERVER_SIZE=$SI_MULTIAPP_SERVER_SIZE
  [ -n "${SI_MULTIAPP_SERVER_ORIG_SHA:-}" ] && SERVER_ORIG_SHA=$SI_MULTIAPP_SERVER_ORIG_SHA
  [ -n "${SI_MULTIAPP_SERVER_PATCH_SHA:-}" ] && SERVER_PATCH_SHA=$SI_MULTIAPP_SERVER_PATCH_SHA
  [ -n "${SI_MULTIAPP_DAEMON_SIZE:-}" ] && DAEMON_SIZE=$SI_MULTIAPP_DAEMON_SIZE
  [ -n "${SI_MULTIAPP_DAEMON_ORIG_SHA:-}" ] && DAEMON_ORIG_SHA=$SI_MULTIAPP_DAEMON_ORIG_SHA
  [ -n "${SI_MULTIAPP_DAEMON_PATCH_SHA:-}" ] && DAEMON_PATCH_SHA=$SI_MULTIAPP_DAEMON_PATCH_SHA
  [ -n "${SI_MULTIAPP_SERVER_BODY_OFF:-}" ] && SERVER_BODY_OFF=$SI_MULTIAPP_SERVER_BODY_OFF
  [ -n "${SI_MULTIAPP_DAEMON_BR_OFF:-}" ] && DAEMON_BR_OFF=$SI_MULTIAPP_DAEMON_BR_OFF
  [ -n "${SI_MULTIAPP_DAEMON_CAVE_OFF:-}" ] && DAEMON_CAVE_OFF=$SI_MULTIAPP_DAEMON_CAVE_OFF
  [ -n "${SI_MULTIAPP_SERVER_FWD_BODY:-}" ] && SERVER_FWD_BODY=$SI_MULTIAPP_SERVER_FWD_BODY
  [ -n "${SI_MULTIAPP_SERVER_REV_BODY:-}" ] && SERVER_REV_BODY=$SI_MULTIAPP_SERVER_REV_BODY
  [ -n "${SI_MULTIAPP_SERVER_FWD_HDR:-}" ] && SERVER_FWD_HDR=$SI_MULTIAPP_SERVER_FWD_HDR
  [ -n "${SI_MULTIAPP_SERVER_REV_HDR:-}" ] && SERVER_REV_HDR=$SI_MULTIAPP_SERVER_REV_HDR
  [ -n "${SI_MULTIAPP_DAEMON_FWD_BR:-}" ] && DAEMON_FWD_BR=$SI_MULTIAPP_DAEMON_FWD_BR
  [ -n "${SI_MULTIAPP_DAEMON_REV_BR:-}" ] && DAEMON_REV_BR=$SI_MULTIAPP_DAEMON_REV_BR
  [ -n "${SI_MULTIAPP_DAEMON_FWD_CAVE:-}" ] && DAEMON_FWD_CAVE=$SI_MULTIAPP_DAEMON_FWD_CAVE
  [ -n "${SI_MULTIAPP_DAEMON_REV_CAVE:-}" ] && DAEMON_REV_CAVE=$SI_MULTIAPP_DAEMON_REV_CAVE
fi

# ---- 基础工具 -----------------------------------------------------------------
log_line() {
  _t=$(date '+%m-%d %H:%M:%S' 2>/dev/null)
  printf '[%s] %s\n' "$_t" "$*" >> "$LOG" 2>/dev/null
}

hash_file() {   # $1=file -> stdout sha256（失败返回 1）
  [ -f "$1" ] || return 1
  command -v sha256sum >/dev/null 2>&1 || return 1
  sha256sum "$1" 2>/dev/null | awk '{print $1}'
}

file_size() {
  [ -f "$1" ] || return 1
  wc -c < "$1" 2>/dev/null | tr -d ' \t\r\n'
}

write_bytes() {   # $1=file $2=offset $3=printf 格式串（八进制转义）
  [ -f "$1" ] || return 1
  printf "$3" 2>/dev/null | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null || return 1
  return 0
}

chattr_cmd() {   # $1=+i/-i $2=file；不可用时返回 1，但不影响补丁本身
  command -v chattr >/dev/null 2>&1 || return 1
  chattr "$1" "$2" 2>/dev/null
}

read_prop() {   # $1=prop 文件 $2=键
  [ -r "$1" ] || return 1
  sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1
}

read_sdk() {
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_SDK:-}" ]; then
    printf '%s\n' "$SI_MULTIAPP_SDK"
    return 0
  fi
  getprop ro.build.version.sdk 2>/dev/null | tr -d ' \r\n'
}

read_si_version() {
  [ -r "$SI_DIR/.server_version" ] || return 1
  _v=$(cat "$SI_DIR/.server_version" 2>/dev/null | tr -d ' \r\n')
  case "$_v" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s\n' "$_v"
}

# 用户列表：优先 pm/cmd（root 下可用），文本 XML 兜底。
# A17 起 /data/system/users/userlist.xml 是 ABX 二进制，sed 解析必然为空，不能当作“没有用户”。
list_users() {
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_USERS_FAIL:-}" ]; then
    return 1
  fi
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_USERS:-}" ]; then
    printf '%s\n' "$SI_MULTIAPP_USERS" | tr ' \t,' '\n' | sed '/^$/d'
    return 0
  fi
  _pm=pm
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_PM_CMD:-}" ]; then _pm=$SI_MULTIAPP_PM_CMD; fi
  if command -v "$_pm" >/dev/null 2>&1; then
    _out=$(timeout 5 "$_pm" list users 2>/dev/null) || _out=''
    _ids=$(printf '%s\n' "$_out" | sed -n 's/.*UserInfo{\([0-9][0-9]*\):.*/\1/p')
    if [ -n "$_ids" ]; then
      printf '%s\n' "$_ids"
      return 0
    fi
  fi
  if [ -r /data/system/users/userlist.xml ]; then
    _ids=$(sed -n 's/.*<user id="\([0-9][0-9]*\)".*/\1/p' /data/system/users/userlist.xml 2>/dev/null)
    if [ -n "$_ids" ]; then
      printf '%s\n' "$_ids"
      return 0
    fi
  fi
  if command -v cmd >/dev/null 2>&1; then
    _ids=$(timeout 5 cmd user list 2>/dev/null | sed -n 's/.*UserInfo{\([0-9][0-9]*\):.*/\1/p')
    if [ -n "$_ids" ]; then
      printf '%s\n' "$_ids"
      return 0
    fi
  fi
  return 1
}

# 返回 0=可支持；1=存在其它用户。USERS_LIST 供 check 输出可观测性（unknown=读不到）。
users_ok() {
  USERS_LIST=''
  _ids=$(list_users 2>/dev/null) || { USERS_LIST='unknown'; return 0; }   # 读不到：fail-open 但可观测
  [ -n "$_ids" ] || { USERS_LIST='unknown'; return 0; }
  USERS_LIST=$(printf '%s\n' "$_ids" | sed '/^$/d' | sort -u | tr '\n' ',' | sed 's/,$//')
  for _u in $(printf '%s\n' "$_ids" | sed '/^$/d'); do
    case "$_u" in
      ''|0|"$CLONE_USER_ID") ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# ---- 文件状态 -----------------------------------------------------------------
server_path() { printf '%s\n' "$SI_BIN/server-v$1.dex"; }
daemon_path() { printf '%s\n' "$SI_BIN/daemon-v$1"; }

file_state() {   # $1=path $2=orig_sha $3=patch_sha $4=size -> original|patched|unknown|absent
  [ -f "$1" ] || { printf 'absent\n'; return 0; }
  _sz=$(file_size "$1")
  if [ "$_sz" != "$4" ]; then printf 'unknown\n'; return 0; fi
  _h=$(hash_file "$1") || { printf 'unknown\n'; return 0; }
  if [ "$_h" = "$2" ]; then printf 'original\n'; return 0; fi
  if [ "$_h" = "$3" ]; then printf 'patched\n'; return 0; fi
  printf 'unknown\n'
}

server_state() { file_state "$(server_path "$1")" "$SERVER_ORIG_SHA" "$SERVER_PATCH_SHA" "$SERVER_SIZE"; }
daemon_state() { file_state "$(daemon_path "$1")" "$DAEMON_ORIG_SHA" "$DAEMON_PATCH_SHA" "$DAEMON_SIZE"; }

backup_path() { printf '%s/%s.orig\n' "$BACKUP_DIR" "$1"; }

backup_file() {   # $1=源文件 $2=名字
  mkdir -p "$BACKUP_DIR" 2>/dev/null || return 1
  chmod 700 "$BACKUP_DIR" 2>/dev/null
  _bp=$(backup_path "$2")
  _sh=$(hash_file "$1") || return 1
  if [ -f "$_bp" ] && [ "$(hash_file "$_bp")" = "$_sh" ]; then chmod 600 "$_bp" 2>/dev/null; return 0; fi
  cp -f "$1" "$_bp" 2>/dev/null || return 1
  chmod 600 "$_bp" 2>/dev/null
  [ "$(hash_file "$_bp")" = "$_sh" ]
}

# ---- 门禁 ---------------------------------------------------------------------
# 全局收集：GATE_OK、GATE_MSG、SDK、SIVER、SERVER_PATCH_NEEDED、USERS_KNOWN/USERS_LIST
collect_gates() {
  GATE_OK=1
  GATE_MSG=''
  SERVER_PATCH_NEEDED=0
  USERS_LIST='unknown'
  SDK=$(read_sdk)
  case "$SDK" in 35|36|37) ;; *) GATE_OK=0; GATE_MSG="系统版本不支持（$SDK）";; esac
  SIVER=$(read_si_version) || { GATE_OK=0; GATE_MSG='未找到 SI 版本信息'; SIVER=''; }
  if [ -n "$SIVER" ]; then
    if [ "$SIVER" != "$ADAPTED_SI_VERSION" ]; then
      GATE_OK=0
      GATE_MSG="SI 版本未适配（当前 $SIVER）"
    else
      _ss=$(server_state "$SIVER")
      _ds=$(daemon_state "$SIVER")
      case "$_ss" in
        original|patched) ;;
        *) GATE_OK=0; GATE_MSG='SI 服务端文件版本未知' ;;
      esac
      case "$_ds" in
        original|patched) ;;
        *) GATE_OK=0; GATE_MSG='SI 守护文件版本未知' ;;
      esac
    fi
  fi
  # 增强模块版本：与本模块 module.prop 里适配的版本一致
  _want_v=$(read_prop "$OWN_PROP" siPatchVersion)
  _want_c=$(read_prop "$OWN_PROP" siPatchVersionCode)
  _got_v=$(read_prop "$SI_MODULE_PROP" version)
  _got_c=$(read_prop "$SI_MODULE_PROP" versionCode)
  if [ -z "$_want_v" ] || [ -z "$_want_c" ]; then
    GATE_OK=0; GATE_MSG='本模块缺少目标增强模块版本信息'
  elif [ "$_got_v" != "$_want_v" ] || [ "$_got_c" != "$_want_c" ]; then
    GATE_OK=0; GATE_MSG="增强模块版本不匹配（当前 ${_got_v:-?}）"
  fi
  if ! users_ok; then
    GATE_OK=0; GATE_MSG='检测到其它用户（工作资料/多用户），暂不支持'
  fi
  case "$SDK" in
    37) SERVER_PATCH_NEEDED=1 ;;
    *)  SERVER_PATCH_NEEDED=0 ;;
  esac
}

# ---- 状态收集 -----------------------------------------------------------------
MARKER_APPLIED=0
read_marker() {
  MARKER_APPLIED=0
  [ -f "$MARKER" ] || return 0
  MARKER_APPLIED=1
}

write_marker() {   # $1=sdk $2=si version；写后回读校验
  mkdir -p "$DATA" 2>/dev/null
  printf 'v1\napplied=1\nsdk=%s\nsi=%s\nts=%s\n' "$1" "$2" "$(date +%s 2>/dev/null)" > "$MARKER" 2>/dev/null || return 1
  grep -q '^applied=1$' "$MARKER" 2>/dev/null || return 1
  return 0
}

remove_marker() { rm -f "$MARKER" 2>/dev/null; }

runtime_state() {   # 期望的守护文件状态：$1=patched|original
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_RUNTIME_FORCE:-}" ]; then
    printf '%s\n' "$SI_MULTIAPP_RUNTIME_FORCE"
    return 0
  fi
  _pids=$(pidof storage_isolation_daemon 2>/dev/null)
  if [ -z "$_pids" ]; then printf 'down\n'; return 0; fi
  _want=''
  case "$1" in
    patched) _want=$DAEMON_PATCH_SHA ;;
    original) _want=$DAEMON_ORIG_SHA ;;
  esac
  for _p in $_pids; do
    _h=$(hash_file "/proc/$_p/exe" 2>/dev/null) || continue
    if [ "$_h" = "$_want" ]; then printf 'current\n'; return 0; fi
    printf 'stale\n'; return 0
  done
  printf 'unknown\n'
}

collect_state() {
  collect_gates
  read_marker
  SS='n/a'; DS='unknown'
  if [ -n "$SIVER" ]; then
    _need_srv=0
    [ "$SERVER_PATCH_NEEDED" = 1 ] && _need_srv=1
    if [ "$_need_srv" = 1 ]; then
      SS=$(server_state "$SIVER")
    fi
    DS=$(daemon_state "$SIVER")
  fi

  _want_daemon='original'
  [ "$MARKER_APPLIED" = 1 ] && _want_daemon='patched'
  RT=$(runtime_state "$_want_daemon")

  if [ "$GATE_OK" = 0 ]; then
    STATE='unsupported'
  elif [ "$MARKER_APPLIED" = 1 ]; then
    if { [ "$SERVER_PATCH_NEEDED" = 0 ] || [ "$SS" = patched ]; } && [ "$DS" = patched ]; then
      STATE='on'
    elif [ "$SS" = original ] || [ "$SS" = 'n/a' ]; then
      STATE='partial'
      GATE_MSG='开关已开启但补丁被覆盖，开机或重新开启会重新对齐'
    else
      STATE='partial'
      GATE_MSG='补丁状态不完整'
    fi
  else
    if { [ "$SS" = original ] || [ "$SS" = 'n/a' ]; } && [ "$DS" = original ]; then
      STATE='off'
    else
      STATE='partial'
      GATE_MSG='检测到未记录的补丁残留'
    fi
  fi
}

print_check() {
  printf 'MULTIAPP_STATE=%s\n' "$STATE"
  printf 'MULTIAPP_APPLIED=%s\n' "$MARKER_APPLIED"
  printf 'MULTIAPP_SDK=%s\n' "${SDK:-?}"
  printf 'MULTIAPP_SI_VERSION=%s\n' "${SIVER:-?}"
  printf 'MULTIAPP_SERVER=%s\n' "$SS"
  printf 'MULTIAPP_DAEMON=%s\n' "$DS"
  printf 'MULTIAPP_RUNTIME=%s\n' "$RT"
  printf 'MULTIAPP_SERVER_PATCH_NEEDED=%s\n' "$SERVER_PATCH_NEEDED"
  printf 'MULTIAPP_USERS=%s\n' "${USERS_LIST:-unknown}"
  printf 'MULTIAPP_MSG=%s\n' "$(printf '%s' "${GATE_MSG:-}" | tr '\n' ' ')"
}

# 动作结束统一出口：RESULT + 完整状态键；$2=附加提示（写入 MULTIAPP_MSG）
print_action_result() {   # $1=ok|fail|busy [$2=msg]
  printf 'MULTIAPP_RESULT=%s\n' "$1"
  collect_state
  [ -n "${2:-}" ] && GATE_MSG=$2
  print_check
}

# ---- 补丁字节动作 -------------------------------------------------------------
apply_server_bytes() {   # $1=文件
  write_bytes "$1" "$SERVER_BODY_OFF" "$SERVER_FWD_BODY" || return 1
  write_bytes "$1" 8 "$SERVER_FWD_HDR" || return 1
  [ "$(hash_file "$1")" = "$SERVER_PATCH_SHA" ]
}

restore_server_bytes() {   # $1=文件
  write_bytes "$1" "$SERVER_BODY_OFF" "$SERVER_REV_BODY" || return 1
  write_bytes "$1" 8 "$SERVER_REV_HDR" || return 1
  [ "$(hash_file "$1")" = "$SERVER_ORIG_SHA" ]
}

apply_daemon_bytes() {   # $1=文件
  write_bytes "$1" "$DAEMON_BR_OFF" "$DAEMON_FWD_BR" || return 1
  write_bytes "$1" "$DAEMON_CAVE_OFF" "$DAEMON_FWD_CAVE" || return 1
  [ "$(hash_file "$1")" = "$DAEMON_PATCH_SHA" ]
}

restore_daemon_bytes() {   # $1=文件
  write_bytes "$1" "$DAEMON_BR_OFF" "$DAEMON_REV_BR" || return 1
  write_bytes "$1" "$DAEMON_CAVE_OFF" "$DAEMON_REV_CAVE" || return 1
  [ "$(hash_file "$1")" = "$DAEMON_ORIG_SHA" ]
}

# 还原单个已知文件：原版=已还原；补丁版=反向写字节；未知=按需用备份整份覆盖。
restore_file() {   # $1=path $2=orig_sha $3=patch_sha $4=backup 名 $5=server|daemon [$6=force]
  _p=$1
  [ -f "$_p" ] || return 1
  _h=$(hash_file "$_p") || return 1
  [ "$_h" = "$2" ] && return 0
  chattr_cmd -i "$_p" 2>/dev/null
  if [ "$_h" = "$3" ]; then
    case "$5" in
      server) restore_server_bytes "$_p" ;;
      daemon) restore_daemon_bytes "$_p" ;;
      *) return 1 ;;
    esac
    [ "$(hash_file "$_p")" = "$2" ] && return 0
  fi
  _bp=$(backup_path "$4")
  if [ "${6:-0}" = 1 ] || [ "$_h" = "$3" ]; then
    if [ -f "$_bp" ] && [ "$(hash_file "$_bp")" = "$2" ]; then
      cp -f "$_bp" "$_p" 2>/dev/null || return 1
      [ "$(hash_file "$_p")" = "$2" ] || return 1
      return 0
    fi
  fi
  return 1
}

# 扫描 $SI_BIN 下任意版本文件名里已知的补丁残留（SI 升级/中断后仍能兜住）。
# 输出：每行 "<path> <server|daemon> <version>"；返回 0=找到，1=无。
scan_patched_residues() {
  _found=1
  for _f in "$SI_BIN"/daemon-v*; do
    [ -f "$_f" ] || continue
    _h=$(hash_file "$_f") || continue
    if [ "$_h" = "$DAEMON_PATCH_SHA" ]; then
      _v=${_f##*/daemon-v}
      printf '%s daemon %s\n' "$_f" "$_v"
      _found=0
    fi
  done
  for _f in "$SI_BIN"/server-v*.dex; do
    [ -f "$_f" ] || continue
    _h=$(hash_file "$_f") || continue
    if [ "$_h" = "$SERVER_PATCH_SHA" ]; then
      _v=${_f##*/server-v}
      _v=${_v%.dex}
      printf '%s server %s\n' "$_f" "$_v"
      _found=0
    fi
  done
  return "$_found"
}

# ---- SI 启停 -------------------------------------------------------------------
stop_si() {
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_SKIP_RESTART:-}" ]; then
    return 0
  fi
  for _p in $(pidof storage_isolation_daemon 2>/dev/null); do kill "$_p" 2>/dev/null; done
  for _p in $(pidof storage_isolation 2>/dev/null); do kill "$_p" 2>/dev/null; done
  _i=0
  while [ "$_i" -lt 10 ]; do
    _d=$(pidof storage_isolation_daemon 2>/dev/null)
    _s=$(pidof storage_isolation 2>/dev/null)
    [ -z "$_d" ] && [ -z "$_s" ] && return 0
    sleep 1
    _i=$((_i + 1))
  done
  # 10 秒仍未退出：强杀后再等 3 秒，仍不退则报失败（不写“以旧进程改写文件”）
  for _p in $(pidof storage_isolation_daemon 2>/dev/null); do kill -9 "$_p" 2>/dev/null; done
  for _p in $(pidof storage_isolation 2>/dev/null); do kill -9 "$_p" 2>/dev/null; done
  _i=0
  while [ "$_i" -lt 3 ]; do
    _d=$(pidof storage_isolation_daemon 2>/dev/null)
    _s=$(pidof storage_isolation 2>/dev/null)
    [ -z "$_d" ] && [ -z "$_s" ] && return 0
    sleep 1
    _i=$((_i + 1))
  done
  log_line 'stop SI failed: daemon/server still running'
  return 1
}

start_si() {
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_MULTIAPP_SKIP_RESTART:-}" ]; then
    log_line 'restart skipped (test)'
    return 0
  fi
  if [ ! -x "$SI_ZM/starter" ]; then
    log_line 'start failed: starter missing'
    return 1
  fi
  if command -v setsid >/dev/null 2>&1; then
    ( cd "$SI_ZM" && ZYGISK_ENABLED=true setsid ./starter >/dev/null 2>&1 </dev/null & )
  else
    ( cd "$SI_ZM" && ZYGISK_ENABLED=true nohup ./starter >/dev/null 2>&1 </dev/null & )
  fi
  _i=0
  while [ "$_i" -lt 20 ]; do
    if pidof storage_isolation_daemon >/dev/null 2>&1; then break; fi
    sleep 1
    _i=$((_i + 1))
  done
  if ! pidof storage_isolation_daemon >/dev/null 2>&1; then
    log_line 'start failed: daemon not running'
    return 1
  fi
  # 校验新 daemon 加载的是当前磁盘文件（避免旧进程/双实例误判成功）
  # SI 版本未知时无法定位磁盘文件，只确认进程已起来（关闭/还原路径不依赖版本号）。
  if [ -z "$SIVER" ]; then
    log_line 'start: SI version unknown, skip exe sha check'
    return 0
  fi
  _fsha=$(hash_file "$(daemon_path "$SIVER")") || return 1
  for _p in $(pidof storage_isolation_daemon 2>/dev/null); do
    _h=$(hash_file "/proc/$_p/exe" 2>/dev/null) || continue
    if [ "$_h" = "$_fsha" ]; then return 0; fi
  done
  log_line 'start failed: daemon exe sha mismatch with disk file'
  return 1
}

# ---- 锁 -----------------------------------------------------------------------
acquire_lock() {
  mkdir -p "$DATA" 2>/dev/null
  if mkdir "$LOCKDIR" 2>/dev/null; then
    _bid=''
    [ -r /proc/sys/kernel/random/boot_id ] && read -r _bid < /proc/sys/kernel/random/boot_id 2>/dev/null
    printf 'pid=%s\nts=%s\nboot=%s\n' "$$" "$(date +%s 2>/dev/null)" "$_bid" > "$LOCKDIR/info" 2>/dev/null
    return 0
  fi
  _lp=$(sed -n 's/^pid=//p' "$LOCKDIR/info" 2>/dev/null | head -1)
  _lt=$(sed -n 's/^ts=//p' "$LOCKDIR/info" 2>/dev/null | head -1)
  _lb=$(sed -n 's/^boot=//p' "$LOCKDIR/info" 2>/dev/null | head -1)
  _bid=''
  [ -r /proc/sys/kernel/random/boot_id ] && read -r _bid < /proc/sys/kernel/random/boot_id 2>/dev/null
  _stale=0
  case "$_lp" in ''|*[!0-9]*) _stale=1 ;; *) [ -d "/proc/$_lp" ] || _stale=1 ;; esac
  if [ "$_bid" != "$_lb" ]; then _stale=1; fi
  case "$_lt" in
    ''|*[!0-9]*) ;;
    *) _now=$(date +%s 2>/dev/null); [ $((_now - _lt)) -gt 600 ] && _stale=1 ;;
  esac
  if [ "$_stale" != 1 ]; then return 1; fi
  rm -rf "$LOCKDIR" 2>/dev/null
  mkdir "$LOCKDIR" 2>/dev/null || return 1
  printf 'pid=%s\nts=%s\nboot=%s\n' "$$" "$(date +%s 2>/dev/null)" "$_bid" > "$LOCKDIR/info" 2>/dev/null
  return 0
}

release_lock() { rm -rf "$LOCKDIR" 2>/dev/null; }

cleanup() { release_lock; }

# ---- 开启 / 关闭 / 清理 --------------------------------------------------------
# 清理所有已知补丁残留（任意版本文件名）并尽量恢复原版；返回 0=全部还原，1=仍有未知文件
clean_all_patches() {   # $1=force(0/1) $2=strict_current(0/1)：当前版本文件是否应视作“我们改过”
  _force=${1:-0}
  _strict=${2:-0}
  # 1) 扫 $SI_BIN 下任意版本文件名的已知补丁，反向写回原字节
  _list=$(scan_patched_residues 2>/dev/null) || _list=''
  _clean_bad=0
  while IFS=' ' read -r _p _kind _v; do
    [ -n "$_p" ] || continue
    chattr_cmd -i "$_p" 2>/dev/null
    case "$_kind" in
      server) restore_server_bytes "$_p" >/dev/null 2>&1 || _clean_bad=1 ;;
      daemon) restore_daemon_bytes "$_p" >/dev/null 2>&1 || _clean_bad=1 ;;
    esac
  done <<EOF
$_list
EOF
  _rest=$(scan_patched_residues 2>/dev/null) || _rest=''
  [ -z "$_rest" ] || return 1
  # 反向写回失败时文件可能变成未知内容、不再被 scan 识别，必须显式按返回值判定
  [ "$_clean_bad" = 0 ] || return 1
  # 2) 当前版本文件若是未知版本，只有 strict（marker 记录的就是当前版本）时才处理：
  #    有 --force 且备份有效则整份恢复，否则报错。SI 已升级时当前版本文件是 SI 自己的，不能动。
  if [ -n "$SIVER" ] && [ "$_strict" = 1 ]; then
    _sp=$(server_path "$SIVER")
    _dp=$(daemon_path "$SIVER")
    while IFS='|' read -r _kind _p _osha _psha _size _bname; do
      [ -n "$_kind" ] || continue
      [ -f "$_p" ] || continue
      _st=$(file_state "$_p" "$_osha" "$_psha" "$_size")
      [ "$_st" = unknown ] || continue
      _bp=$(backup_path "$_bname")
      if [ "$_force" = 1 ] && [ -f "$_bp" ] && [ "$(hash_file "$_bp")" = "$_osha" ]; then
        chattr_cmd -i "$_p" 2>/dev/null
        cp -f "$_bp" "$_p" 2>/dev/null
        _st=$(file_state "$_p" "$_osha" "$_psha" "$_size")
      fi
      [ "$_st" = original ] || return 1
    done <<EOF
server|$_sp|$SERVER_ORIG_SHA|$SERVER_PATCH_SHA|$SERVER_SIZE|server-v$SIVER.dex
daemon|$_dp|$DAEMON_ORIG_SHA|$DAEMON_PATCH_SHA|$DAEMON_SIZE|daemon-v$SIVER
EOF
  fi
  return 0
}

# 关闭多开支持：还原所有已知补丁；无残留时不动 SI。返回 0=关净，1=有未知残留需人工处理
do_disable() {   # $1=force(0/1) $2=manual(0/1)：用户手动还原/卸载=1，开机自动关闭=0
  _force=${1:-0}
  _manual=${2:-0}
  _strict=0
  _msi=''
  if [ -f "$MARKER" ]; then
    _msi=$(sed -n 's/^si=//p' "$MARKER" 2>/dev/null | head -1)
  fi
  if [ -n "$_msi" ]; then
    [ "$_msi" = "$SIVER" ] && _strict=1
  else
    _strict=$_manual
  fi
  _dirty=0
  _res=$(scan_patched_residues 2>/dev/null) || _res=''
  [ -n "$_res" ] && _dirty=1
  if [ -n "$SIVER" ]; then
    _sp=$(server_path "$SIVER")
    _dp=$(daemon_path "$SIVER")
    _sst=$(file_state "$_sp" "$SERVER_ORIG_SHA" "$SERVER_PATCH_SHA" "$SERVER_SIZE")
    _dst=$(file_state "$_dp" "$DAEMON_ORIG_SHA" "$DAEMON_PATCH_SHA" "$DAEMON_SIZE")
    case "$_sst" in patched) _dirty=1 ;; unknown) [ "$_strict" = 1 ] && _dirty=1 ;; esac
    case "$_dst" in patched) _dirty=1 ;; unknown) [ "$_strict" = 1 ] && _dirty=1 ;; esac
    if [ "$_strict" = 1 ] && [ "$_force" = 0 ]; then
      case "$_sst$_dst" in *unknown*) return 1 ;; esac
    fi
  fi
  if [ "$_dirty" = 0 ]; then remove_marker; return 0; fi
  if ! stop_si; then
    log_line 'disable: stop SI failed'
    return 1
  fi
  if ! clean_all_patches "$_force" "$_strict"; then
    log_line 'disable: unknown files remain, restart SI and keep marker'
    start_si >/dev/null 2>&1
    return 1
  fi
  remove_marker
  if ! start_si >/dev/null 2>&1; then
    log_line 'disable: start SI failed'
    DISABLE_START_FAILED=1
  fi
  return 0
}

# ---- 应用 / 还原 ---------------------------------------------------------------
do_apply() {
  collect_gates
  if [ "$GATE_OK" = 0 ]; then
    log_line "apply refused: $GATE_MSG"
    print_action_result fail "$GATE_MSG"
    return 1
  fi
  if ! acquire_lock; then
    print_action_result busy '另一个操作正在进行'
    return 2
  fi
  trap 'cleanup; exit 130' HUP INT TERM
  trap cleanup EXIT

  _need_server=0
  [ "$SERVER_PATCH_NEEDED" = 1 ] && _need_server=1
  _sp=$(server_path "$SIVER")
  _dp=$(daemon_path "$SIVER")

  collect_state
  if [ "$STATE" = on ] && [ "$RT" = current ]; then
    if ! write_marker "$SDK" "$SIVER"; then
      log_line 'apply: write marker failed'
      print_action_result fail '写入状态文件失败'
      return 1
    fi
    print_action_result ok
    return 0
  fi
  if [ "$STATE" = on ] && [ "$RT" != current ]; then
    log_line "apply: files patched but runtime $RT, restarting SI"
    if ! stop_si; then
      log_line 'apply: stop SI before restart failed'
      print_action_result fail '停止 SI 失败，请重启手机后再试'
      return 1
    fi
    start_si || true
    sleep 2
    collect_state
    if [ "$STATE" = on ] && [ "$RT" = current ]; then
      write_marker "$SDK" "$SIVER" || true
      print_action_result ok
      return 0
    fi
    print_action_result fail '补丁已就位但 SI 运行时未加载，请重启手机后再试'
    return 1
  fi

  _ss=$(server_state "$SIVER")
  _ds=$(daemon_state "$SIVER")
  if [ "$_need_server" = 1 ] && [ "$_ss" = unknown ]; then
    log_line 'apply refused: server state unknown'
    print_action_result fail 'SI 服务端文件不是已知版本'
    return 1
  fi
  if [ "$_ds" = unknown ]; then
    log_line 'apply refused: daemon state unknown'
    print_action_result fail 'SI 守护文件不是已知版本'
    return 1
  fi

  # 备份原始文件（仅当当前是原版）
  if [ "$_need_server" = 1 ] && [ "$_ss" = original ]; then
    if ! backup_file "$_sp" "server-v$SIVER.dex"; then
      print_action_result fail '备份 SI 服务端失败'
      return 1
    fi
  fi
  if [ "$_ds" = original ]; then
    if ! backup_file "$_dp" "daemon-v$SIVER"; then
      print_action_result fail '备份 SI 守护失败'
      return 1
    fi
  fi

  if ! stop_si; then
    print_action_result fail '停止 SI 失败，未修改任何文件'
    return 1
  fi
  _bad=0
  # 只对真正会被改写的文件解除/重设不可变位：SDK 35/36 不写 server 补丁，
  # 若也给 server 置 +i，关闭/卸载后会把用户 SI 的原始文件留在不可变状态。
  if [ "$_need_server" = 1 ]; then
    chattr_cmd -i "$_sp" 2>/dev/null
  fi
  chattr_cmd -i "$_dp" 2>/dev/null
  if [ "$_need_server" = 1 ] && [ "$_ss" = original ]; then
    apply_server_bytes "$_sp" || _bad=1
  fi
  if [ "$_ds" = original ]; then
    apply_daemon_bytes "$_dp" || _bad=1
  fi
  if [ "$_need_server" = 1 ]; then
    [ "$(server_state "$SIVER")" = patched ] || _bad=1
  fi
  [ "$(daemon_state "$SIVER")" = patched ] || _bad=1

  if [ "$_bad" = 1 ]; then
    log_line 'apply failed, rolling back'
    _rb=1
    if [ "$_need_server" = 1 ]; then
      restore_file "$_sp" "$SERVER_ORIG_SHA" "$SERVER_PATCH_SHA" "server-v$SIVER.dex" server 1 >/dev/null 2>&1 || _rb=0
    fi
    restore_file "$_dp" "$DAEMON_ORIG_SHA" "$DAEMON_PATCH_SHA" "daemon-v$SIVER" daemon 1 >/dev/null 2>&1 || _rb=0
    start_si >/dev/null 2>&1 || log_line 'apply rollback: start SI failed'
    if [ "$_rb" = 1 ]; then
      print_action_result fail '写入补丁失败，已回滚'
    else
      print_action_result fail '写入补丁失败且回滚不完整，请查看 multiapp.log 并手动还原'
    fi
    return 1
  fi

  if [ "$_need_server" = 1 ]; then
    chattr_cmd +i "$_sp" 2>/dev/null
  fi
  chattr_cmd +i "$_dp" 2>/dev/null
  if ! write_marker "$SDK" "$SIVER"; then
    log_line 'apply: write marker failed after patch'
    print_action_result fail '写入状态文件失败'
    return 1
  fi
  log_line "applied sdk=$SDK si=$SIVER server_patch=$_need_server"

  if ! start_si; then
    log_line 'apply: restart SI failed'
    print_action_result fail '补丁已写入但 SI 重启失败，请重启手机'
    return 1
  fi
  sleep 2
  collect_state
  if [ "$STATE" = on ] && [ "$RT" = current ]; then
    print_action_result ok
    log_line 'apply ok (state=on runtime=current)'
    return 0
  fi
  log_line "apply failed after restart: state=$STATE"
  print_action_result fail '补丁被 SI 覆盖或未生效，请重试（或重启手机后自动重试）'
  return 1
}

do_restore() {
  _force=0
  [ "${2:-}" = "--force" ] && _force=1
  SIVER=$(read_si_version) || {
    print_action_result fail '找不到 SI 版本信息，无法还原'
    return 1
  }
  if ! acquire_lock; then
    print_action_result busy '另一个操作正在进行'
    return 2
  fi
  trap 'cleanup; exit 130' HUP INT TERM
  trap cleanup EXIT

  collect_gates
  # 与 disable 分支同一契约：do_disable 成功但 SI 重启失败时，文件虽已还原、
  # 运行时却没有生效，必须报 fail/rc1，不能报假成功。
  DISABLE_START_FAILED=0
  if ! do_disable "$_force" 1; then
    log_line 'restore failed'
    print_action_result fail '还原失败：存在未知版本文件且缺少可用备份（可用 restore --force）'
    return 1
  fi
  if [ "${DISABLE_START_FAILED:-0}" = 1 ]; then
    log_line 'restore: files restored but start SI failed'
    print_action_result fail '文件已还原，但 SI 重启失败；请重启手机或手动启动 SI'
    return 1
  fi
  log_line "restored sdk=${SDK:-?} si=$SIVER"
  print_action_result ok
  return 0
}

# ---- 开机对齐 -----------------------------------------------------------------
do_ensure() {
  _mode='manual'
  case "${2:-}" in
    --boot) _mode='boot' ;;
  esac
  if [ "$_mode" = 'boot' ] && [ "$SI_TEST" != 1 ]; then
    _i=0
    while [ "$_i" -lt "$BOOT_WAIT_MAX" ]; do
      _bc=$(getprop sys.boot_completed 2>/dev/null | tr -d ' \r\n')
      [ "$_bc" = 1 ] && break
      sleep 2
      _i=$((_i + 2))
    done
  fi
  read_marker
  collect_gates
  if [ "$MARKER_APPLIED" = 1 ]; then
    if [ "$GATE_OK" = 0 ]; then
      log_line "ensure: gates no longer ok ($GATE_MSG), auto-disable"
      if ! acquire_lock; then return 0; fi
      trap 'cleanup; exit 130' HUP INT TERM
      trap cleanup EXIT
      do_disable 1 0 || log_line 'ensure: auto-disable incomplete'
      return 0
    fi
    collect_state
    if [ "$STATE" = on ] && [ "$RT" = current ]; then
      return 0
    fi
    log_line "ensure: state=$STATE runtime=$RT, re-applying"
    do_apply >/dev/null 2>&1
    return 0
  fi
  # 没有开关记录：清理已知补丁残留（含旧版本文件名），默认关闭更安全
  _res=$(scan_patched_residues 2>/dev/null) || _res=''
  if [ -n "$_res" ]; then
    log_line 'ensure: no marker but patched residue found, restoring'
    if ! acquire_lock; then return 0; fi
    trap 'cleanup; exit 130' HUP INT TERM
    trap cleanup EXIT
    do_disable 1 0 || log_line 'ensure: residue restore incomplete'
  fi
  return 0
}

# ---- 主流程 -------------------------------------------------------------------
CMD=${1:-check}
case "$CMD" in
  check)
    collect_state
    print_check
    exit 0
    ;;
  status)
    collect_state
    printf '多开支持：%s（SDK %s / SI %s / server %s / daemon %s / runtime %s / users %s）\n' \
      "$STATE" "${SDK:-?}" "${SIVER:-?}" "$SS" "$DS" "$RT" "${USERS_LIST:-unknown}"
    [ -n "${GATE_MSG:-}" ] && printf '提示：%s\n' "$GATE_MSG"
    exit 0
    ;;
  apply)
    do_apply
    exit $?
    ;;
  restore)
    do_restore "$@"
    exit $?
    ;;
  disable)
    _df=0
    [ "${2:-}" = "--force" ] && _df=1
    SIVER=$(read_si_version) || SIVER=''
    if ! acquire_lock; then
      printf 'MULTIAPP_RESULT=busy\n'
      exit 2
    fi
    trap 'cleanup; exit 130' HUP INT TERM
    trap cleanup EXIT
    collect_gates
    DISABLE_START_FAILED=0
    if do_disable "$_df" 1; then
      if [ "${DISABLE_START_FAILED:-0}" = 1 ]; then
        print_action_result fail '已还原原版，但 SI 重启失败，请重启手机'
        exit 1
      fi
      print_action_result ok
    else
      print_action_result fail '存在未知版本文件，需人工处理（见 multiapp-backup）'
      exit 1
    fi
    exit 0
    ;;
  ensure)
    do_ensure "$@"
    exit 0
    ;;
  *)
    echo "用法：sh si-multiapp.sh check|status|apply|restore [--force]|disable [--force]|ensure [--boot]" >&2
    exit 2
    ;;
esac

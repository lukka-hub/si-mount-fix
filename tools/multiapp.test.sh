#!/system/bin/sh
# si-multiapp.sh 宿主机单测（R1 修复后新契约）：check/apply/restore/disable/ensure
#
# 覆盖：
#   0) 静态：动作（含 disable）/10 键输出/测试钩子/适配版本常量/关键函数在位
#   1) check：10 键完整与顺序；off；SDK36；RUNTIME_FORCE 取值
#   2) MULTIAPP_USERS 三态：0,999 / 含其它用户 unsupported / 读不到 fail-open=unknown；
#      SI_MULTIAPP_PM_CMD 自定义可读用户列表（合规与不合规两种输出）
#   3) 钩子只在 SI_TEST=1 生效：无 SI_TEST 时 SI_MULTIAPP_* 路径覆盖被忽略（只读 check）
#   4) apply：off→on；文件 sha、双备份、marker（applied/sdk/si/ts）、RESULT+10 键、退出码 0
#   5) 重复 apply 幂等；restore：on→off（RESULT+10 键）
#   6) SDK 36：server 不需要补丁（n/a、仅 daemon 备份）
#   7) 无 marker + 当前版本补丁残留 → partial；restore 清理
#   8) 无 marker + 任意版本文件名补丁残留（旧版本）→ ensure --boot / disable 自动还原
#   9) unsupported：SDK34 / 其它用户 / 增强模块版本不匹配 / 缺文件 / 缺版本信息 /
#      SI 版本未适配 / 服务端或守护文件未知 —— apply 拒绝、不改文件、RESULT+10 键
#  10) 未知 sha：check unsupported（不是 partial）；restore 无 --force 失败、--force 用备份恢复
#  11) restore 不依赖门禁（SDK/用户组合变化后仍能还原）
#  12) ensure --boot：marker+原版→重打；marker+已补丁→不动；无 marker+残留→还原；
#      门禁失效→自动关闭；SI 版本未适配→自动关闭并还原旧版本残留；
#      当前文件未知无备份→保留 marker；当前文件未知有备份→force 恢复后删 marker
#  13) disable：还原全部已知补丁；幂等；不要求门禁；--force 语义；busy/退出码
#  13g) strict/manual：SI 升级后（marker si≠当前版本）当前版本 unknown 文件是 SI 自己的，
#      auto-close/restore/disable 都不动；手动 restore 对“我们改过的 unknown”才要求 --force+备份
#  13h) chattr：只对实际被改写的文件置/解不可变位（SDK36 不碰 server；SDK37 两文件）
#  13i) restore/disable 的 SI 重启失败契约：文件已还原但 start_si 失败 → RESULT=fail/rc1，
#       MSG 提示重启手机或手动启动 SI（与 disable 对齐）；重启正常时 restore 仍 ok/rc0
#  16) uninstall.sh 决策：check 输出 APPLIED=1 在多行中间也能触发 disable --force；clean 态不动作
#  14) busy/锁：锁 info(pid/ts/boot) 格式、活动锁 busy、陈旧锁（死 pid/超时/boot 不符）抢占
#  15) status/未知子命令/用法退出码
#
# 夹具：64 字节小文件扮演 server/daemon；偏移/补丁字节用 SI_MULTIAPP_* 钩子覆盖。
# 补丁字节用 printf %b 的八进制转义生成（与脚本 printf "$fmt" 的格式串同源，如 '\377'）。
# 测试不负责人为 mkdir TMPDIR，但用例内自建临时目录；执行时建议 TMPDIR 指向可写目录。
#
# 用法：TMPDIR=<可写目录> sh tools/multiapp.test.sh
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1
SCRIPT=scripts/si-multiapp.sh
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

T=${TMPDIR:-/tmp}/si-multiapp-test.$$
DATA=$T/data
SIDIR=$T/si
SIBIN=$SIDIR/bin
ZM=$T/zm
OWN=$T/own.prop
SIMOD=$ZM/module.prop
cleanup() {
  [ -n "${BG_PID:-}" ] && kill -9 "$BG_PID" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT INT TERM HUP
mkdir -p "$DATA" "$SIBIN" "$ZM" "$T/binpm" || exit 1

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
sha_of() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
put_bytes() {   # $1=file $2=printf 格式串（%b 解释八进制转义） $3=offset
  printf '%b' "$2" | dd of="$1" bs=1 seek="$3" conv=notrunc 2>/dev/null
}

# ---- 夹具常量：64 字节文件的偏移与补丁字节 -----------------------------------
V=355            # 已适配的 SI 版本（脚本 ADAPTED_SI_VERSION=355）
FV=400           # “其它版本文件名”残留用例的版本号
SZ=64
OFF_HDR=8        # 脚本 apply/restore_server_bytes 固定写 dex 偏移 8
OFF_SRV=48       # 覆盖 SERVER_BODY_OFF
OFF_DBR=20       # 覆盖 DAEMON_BR_OFF
OFF_DCAVE=44     # 覆盖 DAEMON_CAVE_OFF
FWD_SRV_HDR='\001\002\003\004\005\006\007\010'
REV_SRV_HDR='\361\362\363\364\365\366\367\370'
FWD_SRV_BODY='\377'
REV_SRV_BODY='\036'
FWD_DMN_BR='\023\011\000\024'
REV_DMN_BR='\344\043\100\271'
FWD_DMN_CAVE='\344\043\100\271\237\234\017\161'
REV_DMN_CAVE='\360\173\277\251\020\000\000\260'

SERVER_ORIG_SHA=; SERVER_PATCH_SHA=
DAEMON_ORIG_SHA=; DAEMON_PATCH_SHA=
SDK=37; USERS='0 999'; USERS_FAIL=''; PMCMD=''; RF=current; SKIPR=1
BG_PID=''
OUT=; ERR=; RC=0
BOOTID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)

build_fixtures() {
  awk -v n="$SZ" 'BEGIN { for (i = 0; i < n; i++) printf "A" }' > "$T/seed" || exit 1
  cp -f "$T/seed" "$T/server.orig" || exit 1
  put_bytes "$T/server.orig" "$REV_SRV_HDR" "$OFF_HDR"
  put_bytes "$T/server.orig" "$REV_SRV_BODY" "$OFF_SRV"
  cp -f "$T/seed" "$T/daemon.orig" || exit 1
  put_bytes "$T/daemon.orig" "$REV_DMN_BR" "$OFF_DBR"
  put_bytes "$T/daemon.orig" "$REV_DMN_CAVE" "$OFF_DCAVE"
  cp -f "$T/server.orig" "$T/server.patched" || exit 1
  put_bytes "$T/server.patched" "$FWD_SRV_HDR" "$OFF_HDR"
  put_bytes "$T/server.patched" "$FWD_SRV_BODY" "$OFF_SRV"
  cp -f "$T/daemon.orig" "$T/daemon.patched" || exit 1
  put_bytes "$T/daemon.patched" "$FWD_DMN_BR" "$OFF_DBR"
  put_bytes "$T/daemon.patched" "$FWD_DMN_CAVE" "$OFF_DCAVE"
  SERVER_ORIG_SHA=$(sha_of "$T/server.orig")
  SERVER_PATCH_SHA=$(sha_of "$T/server.patched")
  DAEMON_ORIG_SHA=$(sha_of "$T/daemon.orig")
  DAEMON_PATCH_SHA=$(sha_of "$T/daemon.patched")
}
build_fixtures
[ -n "$SERVER_ORIG_SHA" ] && [ -n "$DAEMON_PATCH_SHA" ] || { echo "夹具生成失败"; exit 1; }
SEED_SHA=$(sha_of "$T/seed")
[ -n "$SEED_SHA" ] || { echo "夹具种子失败"; exit 1; }

# 假的 pm：SI_MULTIAPP_PM_CMD 钩子把 list_users 指到它（验证“自定义 pm 命令”）。
printf '#!/bin/sh\necho "UserInfo{0:Owner:0} running"\necho "UserInfo{999:Clone:10} running"\n' > "$T/binpm/pmgood"
printf '#!/bin/sh\necho "UserInfo{0:Owner:0} running"\necho "UserInfo{10:Work:11} running"\n' > "$T/binpm/pmforeign"
chmod 755 "$T/binpm/pmgood" "$T/binpm/pmforeign"

# 假 chattr：只记录调用（R1b B4：SDK35/36 不得给未改写的 server 置不可变位）。
mkdir -p "$T/binchat" || exit 1
cat > "$T/binchat/chattr" <<EOF
#!/bin/sh
printf '%s %s\n' "\$1" "\$2" >> "$T/chattr.log"
exit 0
EOF
chmod 755 "$T/binchat/chattr"
chattr_reset() { rm -f "$T/chattr.log"; }
chattr_calls() { cat "$T/chattr.log" 2>/dev/null; }

# ---- 环境构造 / 运行 ---------------------------------------------------------
write_props() {   # $1=own siPatchVersion $2=own code $3=SI version $4=SI code（省略=匹配）
  _opv=${1:-vTEST}; _opc=${2:-1}; _spv=${3:-vTEST}; _spc=${4:-1}
  printf 'id=si-mount-fix\nversion=vTEST\nversionCode=1\nsiPatchVersion=%s\nsiPatchVersionCode=%s\n' \
    "$_opv" "$_opc" > "$OWN"
  printf 'id=zygisk-storage-isolation\nname=SI\nversion=%s\nversionCode=%s\n' \
    "$_spv" "$_spc" > "$SIMOD"
}
reset_env() {   # 干净环境：原版两文件 + 匹配 props + 默认门禁；无 marker/备份/残留
  rm -rf "$DATA" "$SIDIR" "$ZM"
  rm -f "$T/multiapp.log"
  mkdir -p "$DATA" "$SIBIN" "$ZM" || exit 1
  printf 'id=si-mount-fix\n' > "$OWN"
  write_props
  printf '%s\n' "$V" > "$SIDIR/.server_version"
  cp -f "$T/server.orig" "$SIBIN/server-v$V.dex" || exit 1
  cp -f "$T/daemon.orig" "$SIBIN/daemon-v$V" || exit 1
  SDK=37; USERS='0 999'; USERS_FAIL=''; PMCMD=''; RF=current; SKIPR=1
}
set_patched() {
  cp -f "$T/server.patched" "$SIBIN/server-v$V.dex" || exit 1
  cp -f "$T/daemon.patched" "$SIBIN/daemon-v$V" || exit 1
}
set_unknown() {
  cp -f "$T/seed" "$SIBIN/server-v$V.dex" || exit 1
  cp -f "$T/seed" "$SIBIN/daemon-v$V" || exit 1
}
set_foreign_residue() {   # 旧版本文件名（$FV）的已知补丁残留
  cp -f "$T/server.patched" "$SIBIN/server-v$FV.dex" || exit 1
  cp -f "$T/daemon.patched" "$SIBIN/daemon-v$FV" || exit 1
}
write_marker_file() {   # 模拟“上次开启成功”留下的开关记录
  printf 'v1\napplied=1\nsdk=37\nsi=%s\nts=0\n' "$V" > "$DATA/multiapp.state"
}
make_lock() {   # $1=pid $2=ts $3=boot：按脚本新格式造锁
  mkdir -p "$DATA/.si-multiapp.lock"
  printf 'pid=%s\nts=%s\nboot=%s\n' "$1" "$2" "$3" > "$DATA/.si-multiapp.lock/info"
}
backup_count() { ls -1 "$DATA/multiapp-backup" 2>/dev/null | wc -l | tr -d ' '; }
server_sha() { sha_of "$SIBIN/server-v$V.dex"; }
daemon_sha() { sha_of "$SIBIN/daemon-v$V"; }

run_ma() {
  PATH="$T/binchat:$PATH" \
  SI_TEST=1 \
  SI_MULTIAPP_DATA="$DATA" \
  SI_MULTIAPP_LOG="$T/multiapp.log" \
  SI_MULTIAPP_SI_DIR="$SIDIR" \
  SI_MULTIAPP_SI_BIN="$SIBIN" \
  SI_MULTIAPP_ZM="$ZM" \
  SI_MULTIAPP_OWN_PROP="$OWN" \
  SI_MULTIAPP_SI_MODULE_PROP="$SIMOD" \
  SI_MULTIAPP_SDK="$SDK" \
  SI_MULTIAPP_USERS="$USERS" \
  SI_MULTIAPP_USERS_FAIL="$USERS_FAIL" \
  SI_MULTIAPP_PM_CMD="$PMCMD" \
  SI_MULTIAPP_RUNTIME_FORCE="$RF" \
  SI_MULTIAPP_SKIP_RESTART="$SKIPR" \
  SI_MULTIAPP_SERVER_SIZE="$SZ" \
  SI_MULTIAPP_SERVER_ORIG_SHA="$SERVER_ORIG_SHA" \
  SI_MULTIAPP_SERVER_PATCH_SHA="$SERVER_PATCH_SHA" \
  SI_MULTIAPP_DAEMON_SIZE="$SZ" \
  SI_MULTIAPP_DAEMON_ORIG_SHA="$DAEMON_ORIG_SHA" \
  SI_MULTIAPP_DAEMON_PATCH_SHA="$DAEMON_PATCH_SHA" \
  SI_MULTIAPP_SERVER_BODY_OFF="$OFF_SRV" \
  SI_MULTIAPP_DAEMON_BR_OFF="$OFF_DBR" \
  SI_MULTIAPP_DAEMON_CAVE_OFF="$OFF_DCAVE" \
  SI_MULTIAPP_SERVER_FWD_BODY="$FWD_SRV_BODY" \
  SI_MULTIAPP_SERVER_REV_BODY="$REV_SRV_BODY" \
  SI_MULTIAPP_SERVER_FWD_HDR="$FWD_SRV_HDR" \
  SI_MULTIAPP_SERVER_REV_HDR="$REV_SRV_HDR" \
  SI_MULTIAPP_DAEMON_FWD_BR="$FWD_DMN_BR" \
  SI_MULTIAPP_DAEMON_REV_BR="$REV_DMN_BR" \
  SI_MULTIAPP_DAEMON_FWD_CAVE="$FWD_DMN_CAVE" \
  SI_MULTIAPP_DAEMON_REV_CAVE="$REV_DMN_CAVE" \
  "$TEST_SH" "$SCRIPT" "$@"
}
run_ma_no_test() {   # 不带 SI_TEST：验证所有覆盖钩子都不生效
  SI_TEST='' \
  SI_MULTIAPP_DATA="$DATA" \
  SI_MULTIAPP_LOG="$T/no-test.log" \
  SI_MULTIAPP_SI_DIR="$SIDIR" \
  SI_MULTIAPP_SI_BIN="$SIBIN" \
  SI_MULTIAPP_ZM="$ZM" \
  SI_MULTIAPP_OWN_PROP="$OWN" \
  SI_MULTIAPP_SI_MODULE_PROP="$SIMOD" \
  SI_MULTIAPP_SDK="$SDK" \
  SI_MULTIAPP_USERS="$USERS" \
  SI_MULTIAPP_RUNTIME_FORCE="$RF" \
  SI_MULTIAPP_SKIP_RESTART="$SKIPR" \
  "$TEST_SH" "$SCRIPT" "$@"
}
run_capture() {
  run_ma "$@" >"$T/out" 2>"$T/err"
  RC=$?
  OUT=$(cat "$T/out" 2>/dev/null)
  ERR=$(cat "$T/err" 2>/dev/null)
}
kv() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | head -1; }
has_err() { has "$ERR" "$1"; }

# mksh（设备 /system/bin/sh）把 ${var%%|*}、${var#*|}、${var:-a|b} 里的 | 当模式运算符，
# 会让“按 | 拆串”的代码在真机上取到空字段（R1 的 clean_all_patches 曾因此 force 恢复静默失效）。
# 检测器：扫每行 ${...} 片段，报告“未转义/未加引号/未用 [|]”的 |。转义 \|、“带引号整段”、[|] 不算。
pipe_scan() {   # $1=file -> 输出风险片段
  awk '
  {
    rest = $0
    while ((i = index(rest, "${")) > 0) {
      seg = substr(rest, i + 2)
      j = index(seg, "}")
      if (j == 0) break
      inner = substr(seg, 1, j - 1)
      t = inner
      gsub(/"[^"]*"/, "", t)
      gsub(/\\[|]/, "", t)
      gsub(/\[[|]\]/, "", t)
      if (index(t, "|") > 0) print FNR ": ${" inner "}"
      rest = substr(seg, j + 1)
    }
  }' "$1"
}

CHECK_KEYS="MULTIAPP_STATE MULTIAPP_APPLIED MULTIAPP_SDK MULTIAPP_SI_VERSION MULTIAPP_SERVER MULTIAPP_DAEMON MULTIAPP_RUNTIME MULTIAPP_SERVER_PATCH_NEEDED MULTIAPP_USERS MULTIAPP_MSG "

assert_check_keys() {   # $1=标签
  _ek=$(printf '%s\n' "$OUT" | sed -n 's/^\(MULTIAPP_[A-Z_][A-Z_]*\)=.*/\1/p' | tr '\n' ' ')
  [ "$_ek" = "$CHECK_KEYS" ] && ok "$1：check 10 键且顺序完整" \
    || bad "$1：check 键不对：[$_ek]"
}
assert_action_keys() {   # $1=标签 $2=期望 RESULT
  _ek=$(printf '%s\n' "$OUT" | sed -n 's/^\(MULTIAPP_[A-Z_][A-Z_]*\)=.*/\1/p' | tr '\n' ' ')
  [ "$_ek" = "MULTIAPP_RESULT $CHECK_KEYS" ] && [ "$(kv MULTIAPP_RESULT)" = "$2" ] \
    && ok "$1：RESULT=$2 + 10 键齐全" \
    || bad "$1：动作输出键不对（RESULT=$(kv MULTIAPP_RESULT)，键=[$_ek]）"
}

# ---------- 0) 静态：脚本接口/输出键/钩子/常量/关键函数在位 ----------
[ -f "$SCRIPT" ] && ok "脚本存在：$SCRIPT" || bad "脚本不存在：$SCRIPT"
_static_bad=""
for _h in SI_MULTIAPP_DATA SI_MULTIAPP_SI_DIR SI_MULTIAPP_SI_BIN SI_MULTIAPP_ZM \
          SI_MULTIAPP_OWN_PROP SI_MULTIAPP_SI_MODULE_PROP SI_MULTIAPP_LOG \
          SI_MULTIAPP_SDK SI_MULTIAPP_USERS SI_MULTIAPP_USERS_FAIL SI_MULTIAPP_PM_CMD \
          SI_MULTIAPP_RUNTIME_FORCE SI_MULTIAPP_SKIP_RESTART \
          SI_MULTIAPP_SERVER_SIZE SI_MULTIAPP_SERVER_ORIG_SHA SI_MULTIAPP_SERVER_PATCH_SHA \
          SI_MULTIAPP_DAEMON_SIZE SI_MULTIAPP_DAEMON_ORIG_SHA SI_MULTIAPP_DAEMON_PATCH_SHA \
          SI_MULTIAPP_SERVER_BODY_OFF SI_MULTIAPP_DAEMON_BR_OFF SI_MULTIAPP_DAEMON_CAVE_OFF \
          SI_MULTIAPP_SERVER_FWD_BODY SI_MULTIAPP_SERVER_REV_BODY \
          SI_MULTIAPP_SERVER_FWD_HDR SI_MULTIAPP_SERVER_REV_HDR \
          SI_MULTIAPP_DAEMON_FWD_BR SI_MULTIAPP_DAEMON_REV_BR \
          SI_MULTIAPP_DAEMON_FWD_CAVE SI_MULTIAPP_DAEMON_REV_CAVE; do
  grep -q "$_h" "$SCRIPT" 2>/dev/null || _static_bad="$_static_bad $_h"
done
[ -z "$_static_bad" ] && ok "脚本保留全部 SI_MULTIAPP_* 测试钩子（含 USERS_FAIL/PM_CMD/LOG）" \
  || bad "脚本缺少测试钩子：$_static_bad"
_static_bad=""
for _a in 'check)' 'status)' 'apply)' 'restore)' 'disable)' 'ensure)'; do
  grep -qF "$_a" "$SCRIPT" 2>/dev/null || _static_bad="$_static_bad $_a"
done
[ -z "$_static_bad" ] && ok "脚本提供 check/status/apply/restore/disable/ensure 六个动作" \
  || bad "脚本缺少动作：$_static_bad"
_static_bad=""
for _c in MULTIAPP_USERS MULTIAPP_RESULT ADAPTED_SI_VERSION scan_patched_residues \
          do_disable print_action_result; do
  grep -q "$_c" "$SCRIPT" 2>/dev/null || _static_bad="$_static_bad $_c"
done
[ -z "$_static_bad" ] && ok "脚本含新契约要素（USERS/RESULT/适配版本/残留扫描/disable/统一出口）" \
  || bad "脚本缺少新契约要素：$_static_bad"
grep -q '^ADAPTED_SI_VERSION=355$' "$SCRIPT" && ok "ADAPTED_SI_VERSION=355 与夹具版本一致" \
  || bad "ADAPTED_SI_VERSION 不是 355（夹具需同步）"
grep -q '^LC_ALL=C' "$SCRIPT" && ok "脚本固定 LC_ALL=C（输出可解析）" || bad "脚本缺少 LC_ALL=C"
grep -qF "pid=%s" "$SCRIPT" && grep -qF 'boot=%s' "$SCRIPT" \
  && ok "锁文件写 pid/ts/boot 三元组" || bad "锁文件格式缺少 pid/ts/boot"
# 静态回归（R1 真机 mksh bug）：脚本不得含 mksh 会误解的 ${...|...} 未转义 pipe 模式。
_pipe_bad=$(pipe_scan "$SCRIPT")
[ -z "$_pipe_bad" ] && ok "脚本无 mksh 易错的 \${...|...} pipe 模式（按 | 拆串已改 IFS/转义）" \
  || bad "脚本含 mksh 易错 pipe 模式：$_pipe_bad"
printf '%s\n' 'x=${s%%|*}' 'y=${s#*|}' > "$T/pipebad.sh"
[ -n "$(pipe_scan "$T/pipebad.sh")" ] && ok "mksh pipe 模式检测器能抓到反例（非恒假）" \
  || bad "mksh pipe 模式检测器漏报反例"
printf '%s\n' 'x=${s%%\|*} y=${s#*\|}' 'z=${v:-"a|b"}' 'w=${s%%[|]*}' > "$T/pipeok.sh"
_pipe_ok=$(pipe_scan "$T/pipeok.sh")
[ -z "$_pipe_ok" ] && ok "mksh pipe 模式检测器不误报转义/引号/[|] 写法" \
  || bad "mksh pipe 模式检测器误报：$_pipe_ok"

# ---------- 1) check：10 键完整与 off 态 ----------
reset_env
run_capture check
[ "$RC" = 0 ] && ok "check 退出码 0" || bad "check 退出码 $RC：$ERR"
assert_check_keys "off 态"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "check off 态：STATE=off" || bad "STATE 不是 off：$OUT"
[ "$(kv MULTIAPP_APPLIED)" = 0 ] && ok "OFF：APPLIED=0" || bad "APPLIED 不是 0：$OUT"
[ "$(kv MULTIAPP_SDK)" = 37 ] && ok "SDK=37（钩子）" || bad "SDK 不对：$OUT"
[ "$(kv MULTIAPP_SI_VERSION)" = "$V" ] && ok "SI_VERSION=355（.server_version）" || bad "SI_VERSION 不对：$OUT"
[ "$(kv MULTIAPP_SERVER)" = original ] && ok "OFF：SERVER=original" || bad "SERVER 不是 original：$OUT"
[ "$(kv MULTIAPP_DAEMON)" = original ] && ok "OFF：DAEMON=original" || bad "DAEMON 不是 original：$OUT"
[ "$(kv MULTIAPP_RUNTIME)" = current ] && ok "RUNTIME=current（RUNTIME_FORCE 钩子）" || bad "RUNTIME 不对：$OUT"
[ "$(kv MULTIAPP_SERVER_PATCH_NEEDED)" = 1 ] && ok "SDK 37：SERVER_PATCH_NEEDED=1" \
  || bad "SERVER_PATCH_NEEDED 不是 1：$OUT"
[ "$(kv MULTIAPP_USERS)" = '0,999' ] && ok "USERS=0,999（钩子列表排序去重）" || bad "USERS 不对：$OUT"
printf '%s\n' "$OUT" | grep -q '^MULTIAPP_MSG=$' && ok "OFF：MSG 为空行（键存在）" \
  || bad "缺少空 MULTIAPP_MSG 行：$OUT"
SDK=36
run_capture check
[ "$(kv MULTIAPP_SERVER)" = n/a ] && ok "SDK 36：SERVER=n/a（不补 server）" || bad "SDK 36 SERVER 不对：$OUT"
[ "$(kv MULTIAPP_SERVER_PATCH_NEEDED)" = 0 ] && ok "SDK 36：SERVER_PATCH_NEEDED=0" \
  || bad "SDK 36 SERVER_PATCH_NEEDED 不对：$OUT"
RF=stale
run_capture check
[ "$(kv MULTIAPP_RUNTIME)" = stale ] && ok "RUNTIME_FORCE=stale 时 RUNTIME=stale" || bad "RUNTIME_FORCE 不生效：$OUT"
RF=current

# ---------- 2) MULTIAPP_USERS 三态 与 SI_MULTIAPP_PM_CMD ----------
reset_env
USERS='10 999 0'
run_capture check
[ "$(kv MULTIAPP_USERS)" = '0,10,999' ] && ok "含其它用户：USERS=0,10,999（可观测）" \
  || bad "含其它用户 USERS 不对：$OUT"
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "含其它用户：STATE=unsupported" || bad "其它用户 STATE 不对：$OUT"
has "$(kv MULTIAPP_MSG)" '检测到其它用户' && ok "含其它用户：MSG 提示其它用户" || bad "其它用户 MSG 不对：$OUT"
reset_env
USERS='0 999'
USERS_FAIL=1
run_capture check
[ "$(kv MULTIAPP_USERS)" = unknown ] && ok "用户列表不可读：USERS=unknown（可观测）" \
  || bad "不可读 USERS 不是 unknown：$OUT"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "用户列表不可读：fail-open 判 off" || bad "不可读时 STATE 不对：$OUT"
[ "$RC" = 0 ] && ok "用户列表不可读：check 仍退出 0" || bad "不可读时 check 退出码 $RC"
reset_env
USERS=''
PMCMD="$T/binpm/pmgood"
run_capture check
[ "$(kv MULTIAPP_USERS)" = '0,999' ] && ok "SI_MULTIAPP_PM_CMD 读到用户列表：USERS=0,999" \
  || bad "PM_CMD 用户列表不对：$OUT"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "PM_CMD 合规列表：STATE=off" || bad "PM_CMD 合规时 STATE 不对：$OUT"
reset_env
USERS=''
PMCMD="$T/binpm/pmforeign"
run_capture check
[ "$(kv MULTIAPP_USERS)" = '0,10' ] && ok "PM_CMD 输出含用户 10：USERS=0,10" || bad "PM_CMD foreign USERS 不对：$OUT"
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "PM_CMD 输出含其它用户：unsupported" \
  || bad "PM_CMD foreign STATE 不对：$OUT"

# ---------- 3) 钩子只在 SI_TEST=1 生效（无 SI_TEST 时覆盖被忽略） ----------
reset_env
run_ma_no_test check >"$T/out" 2>"$T/err"
RC=$?
OUT=$(cat "$T/out" 2>/dev/null)
[ "$RC" = 0 ] && ok "无 SI_TEST：check 仍完成（退出码 0）" || bad "无 SI_TEST check 退出码 $RC"
[ "$(kv MULTIAPP_SI_VERSION)" = '?' ] && ok "无 SI_TEST：SI_MULTIAPP_SI_DIR 覆盖被忽略（SI_VERSION=?）" \
  || bad "无 SI_TEST 时路径覆盖生效了：$OUT"
[ "$(kv MULTIAPP_USERS)" = unknown ] && ok "无 SI_TEST：SI_MULTIAPP_USERS 覆盖被忽略（USERS=unknown）" \
  || bad "无 SI_TEST 时用户覆盖生效了：$OUT"
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "无 SI_TEST：真实环境缺失 → unsupported" \
  || bad "无 SI_TEST STATE 不对：$OUT"
[ ! -f "$DATA/multiapp.state" ] && [ ! -f "$DATA/multiapp.log" ] \
  && ok "无 SI_TEST：只读 check 不写夹具 DATA（marker/log 均无）" \
  || bad "无 SI_TEST 时写了夹具 DATA"

# ---------- 4) apply：off→on ----------
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "apply 退出码 0" || bad "apply 退出码 $RC：$OUT / $ERR"
assert_action_keys "apply 成功" ok
[ "$(kv MULTIAPP_STATE)" = on ] && ok "apply 后 STATE=on" || bad "STATE 不是 on：$OUT"
[ "$(kv MULTIAPP_APPLIED)" = 1 ] && ok "apply 后 APPLIED=1" || bad "APPLIED 不是 1：$OUT"
[ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && ok "apply 后 server sha=补丁版" || bad "server sha 不对"
[ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] && ok "apply 后 daemon sha=补丁版" || bad "daemon sha 不对"
[ -f "$DATA/multiapp.state" ] && ok "apply 写开关 marker" || bad "apply 没写 marker"
grep -q '^applied=1$' "$DATA/multiapp.state" 2>/dev/null && ok "marker: applied=1" || bad "marker 无 applied=1"
grep -q "^sdk=37$" "$DATA/multiapp.state" 2>/dev/null && ok "marker: sdk=37" || bad "marker 无 sdk"
grep -q "^si=$V$" "$DATA/multiapp.state" 2>/dev/null && ok "marker: si=355" || bad "marker 无 si"
grep -q '^ts=[0-9][0-9]*$' "$DATA/multiapp.state" 2>/dev/null && ok "marker: ts 为数字（写后回读）" \
  || bad "marker 无数字 ts"
[ "$(backup_count)" = 2 ] && ok "apply 备份两份原版" || bad "备份数不对：$(backup_count)"
[ "$(sha_of "$DATA/multiapp-backup/server-v$V.dex.orig" 2>/dev/null)" = "$SERVER_ORIG_SHA" ] \
  && ok "server 备份=原版 sha" || bad "server 备份 sha 不对"
[ "$(sha_of "$DATA/multiapp-backup/daemon-v$V.orig" 2>/dev/null)" = "$DAEMON_ORIG_SHA" ] \
  && ok "daemon 备份=原版 sha" || bad "daemon 备份 sha 不对"
[ ! -d "$DATA/.si-multiapp.lock" ] && ok "apply 结束释放锁" || bad "apply 后锁未释放"
grep -q "applied sdk=37 si=$V" "$T/multiapp.log" 2>/dev/null \
  && ok "apply 写日志（SI_MULTIAPP_LOG）" || bad "apply 日志缺失：$(cat "$T/multiapp.log" 2>/dev/null)"
run_capture check
[ "$(kv MULTIAPP_STATE)" = on ] && ok "apply 后 check 仍 on" || bad "check 不是 on：$OUT"
[ "$(kv MULTIAPP_SERVER)" = patched ] && [ "$(kv MULTIAPP_DAEMON)" = patched ] \
  && ok "check SERVER/DAEMON=patched" || bad "check 文件状态不对：$OUT"

# ---------- 5) 重复 apply 幂等 + restore→off ----------
_s_sha=$(server_sha); _d_sha=$(daemon_sha); _bn=$(backup_count)
run_capture apply
[ "$RC" = 0 ] && ok "重复 apply 退出码 0（幂等）" || bad "重复 apply 退出码 $RC：$OUT"
assert_action_keys "重复 apply" ok
[ "$(server_sha)" = "$_s_sha" ] && [ "$(daemon_sha)" = "$_d_sha" ] && [ "$(backup_count)" = "$_bn" ] \
  && ok "重复 apply 文件 sha/备份数不变" || bad "重复 apply 有副作用"
run_capture restore
[ "$RC" = 0 ] && ok "restore 退出码 0" || bad "restore 退出码 $RC：$OUT / $ERR"
assert_action_keys "restore 成功" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "restore 还原两文件" || bad "restore 未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "restore 删除 marker" || bad "restore 后 marker 仍在"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "restore 输出 STATE=off" || bad "STATE 不是 off：$OUT"
run_capture check
[ "$(kv MULTIAPP_STATE)" = off ] && ok "restore 后 check off" || bad "restore 后 check 不对：$OUT"

# ---------- 6) SDK 36：server 不需要补丁 ----------
reset_env
SDK=36
run_capture apply
[ "$RC" = 0 ] && ok "SDK 36 apply 退出码 0" || bad "SDK 36 apply 失败：$OUT / $ERR"
assert_action_keys "SDK 36 apply" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && ok "SDK 36 不动 server 文件" || bad "SDK 36 改了 server"
[ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] && ok "SDK 36 只补 daemon" || bad "SDK 36 daemon 未补"
[ "$(kv MULTIAPP_SERVER)" = n/a ] && ok "SDK 36 输出 SERVER=n/a" || bad "SDK 36 SERVER 不对：$OUT"
[ "$(backup_count)" = 1 ] && ok "SDK 36 只备份 daemon" || bad "SDK 36 备份数不对：$(backup_count)"
run_capture restore
[ "$RC" = 0 ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] \
  && ok "SDK 36 restore 恢复两文件" || bad "SDK 36 restore 失败：$OUT"

# ---------- 6b) chattr：只冻结实际被改写的文件（B4 回归） ----------
reset_env
SDK=36
chattr_reset
run_capture apply
[ "$RC" = 0 ] && ok "SDK 36 apply（chattr 用例）" || bad "SDK 36 apply 失败：$OUT"
_c=$(chattr_calls)
has "$_c" "+i $SIBIN/daemon-v$V" && ok "SDK 36：只给实际改写的 daemon 置 +i" \
  || bad "SDK 36 未给 daemon +i：[$_c]"
has "$_c" "$SIBIN/server-v$V.dex" && bad "SDK 36 对未改写的 server 也 chattr：[$_c]" \
  || ok "SDK 36：server 文件完全未触碰不可变位"
run_capture disable
[ "$RC" = 0 ] && ok "SDK 36 disable（chattr 用例）" || bad "SDK 36 disable 失败：$OUT"
_c=$(chattr_calls)
has "$_c" "-i $SIBIN/daemon-v$V" && ok "SDK 36 disable：解除 daemon +i" \
  || bad "SDK 36 disable 未解除 daemon：[$_c]"
has "$_c" "$SIBIN/server-v$V.dex" && bad "SDK 36 disable 仍触碰 server 不可变位：[$_c]" \
  || ok "SDK 36 disable：未触碰 server 不可变位"
# SDK 37：两个文件都被改写 → apply 都 +i；disable 都 -i
reset_env
chattr_reset
run_capture apply
[ "$RC" = 0 ] && ok "SDK 37 apply（chattr 用例）" || bad "SDK 37 apply 失败：$OUT"
_c=$(chattr_calls)
has "$_c" "+i $SIBIN/server-v$V.dex" && ok "SDK 37：server 置 +i" || bad "SDK 37 server 未 +i：[$_c]"
has "$_c" "+i $SIBIN/daemon-v$V" && ok "SDK 37：daemon 置 +i" || bad "SDK 37 daemon 未 +i：[$_c]"
run_capture disable
[ "$RC" = 0 ] && ok "SDK 37 disable（chattr 用例）" || bad "SDK 37 disable 失败：$OUT"
_c=$(chattr_calls)
has "$_c" "-i $SIBIN/server-v$V.dex" && ok "SDK 37 disable：解除 server +i（不留不可变位）" \
  || bad "SDK 37 disable 未解除 server：[$_c]"
has "$_c" "-i $SIBIN/daemon-v$V" && ok "SDK 37 disable：解除 daemon +i" \
  || bad "SDK 37 disable 未解除 daemon：[$_c]"

# ---------- 7) 无 marker + 当前版本补丁残留 → partial；restore 清理 ----------
reset_env
set_patched
run_capture check
[ "$(kv MULTIAPP_STATE)" = partial ] && ok "无 marker+当前版本残留 → partial" || bad "残留态不是 partial：$OUT"
has "$(kv MULTIAPP_MSG)" '未记录的补丁残留' && ok "partial MSG=未记录的补丁残留" || bad "partial MSG 不对：$OUT"
[ "$(kv MULTIAPP_APPLIED)" = 0 ] && ok "partial：APPLIED=0" || bad "partial APPLIED 不对：$OUT"
run_capture restore
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "restore 反向还原当前版本残留" || bad "restore 未还原残留：$OUT / $ERR"
assert_action_keys "restore 残留清理" ok
run_capture check
[ "$(kv MULTIAPP_STATE)" = off ] && ok "清理后 off" || bad "清理后不是 off：$OUT"

# ---------- 8) 无 marker + 任意版本文件名残留（旧版本）→ ensure/disable 自动还原 ----------
reset_env
set_foreign_residue
run_capture check
[ "$(kv MULTIAPP_STATE)" = off ] && ok "旧版本文件名残留：check 只看当前版本 → off（由 ensure/disable 兜底）" \
  || bad "旧版本残留 check 不对：$OUT"
run_capture ensure --boot
[ "$RC" = 0 ] && ok "无 marker+旧版本残留：ensure --boot 退出码 0" || bad "ensure 残留清理退出码 $RC"
[ "$(sha_of "$SIBIN/server-v$FV.dex")" = "$SERVER_ORIG_SHA" ] \
  && [ "$(sha_of "$SIBIN/daemon-v$FV")" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 还原任意版本文件名的补丁残留" || bad "ensure 未还原旧版本残留"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 不写 marker" || bad "ensure 写了 marker"
reset_env
set_foreign_residue
write_marker_file
run_capture disable
[ "$RC" = 0 ] && ok "disable 清理旧版本残留：退出码 0" || bad "disable 清理退出码 $RC"
[ "$(sha_of "$SIBIN/server-v$FV.dex")" = "$SERVER_ORIG_SHA" ] \
  && ok "disable 还原旧版本 server 文件" || bad "disable 未还原旧版本 server"
[ ! -f "$DATA/multiapp.state" ] && ok "disable 删除 marker" || bad "disable 后 marker 仍在"

# ---------- 9) unsupported：apply 拒绝且不改文件（RESULT+10 键） ----------
# 9a SDK 34
reset_env
SDK=34
run_capture apply
[ "$RC" = 1 ] && ok "SDK34 apply 拒绝（退出码 1）" || bad "SDK34 apply 退出码 $RC"
assert_action_keys "SDK34 apply 拒绝" fail
has "$(kv MULTIAPP_MSG)" '系统版本不支持' && ok "SDK34 MSG=系统版本不支持" || bad "SDK34 MSG 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && [ ! -f "$DATA/multiapp.state" ] && [ ! -d "$DATA/multiapp-backup" ] \
  && ok "SDK34 apply 零副作用" || bad "SDK34 apply 有副作用"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "SDK34 check unsupported" || bad "SDK34 STATE 不对：$OUT"
# 9b 其它用户
reset_env
USERS='0 10'
run_capture apply
[ "$RC" = 1 ] && assert_action_keys "其它用户 apply 拒绝" fail
has "$(kv MULTIAPP_MSG)" '检测到其它用户' && ok "其它用户 MSG 正确" || bad "其它用户 MSG 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ ! -f "$DATA/multiapp.state" ] \
  && ok "其它用户 apply 零副作用" || bad "其它用户 apply 有副作用"
# 9c 增强模块版本不匹配
reset_env
write_props vTEST 1 vOTHER 1
run_capture apply
[ "$RC" = 1 ] && assert_action_keys "增强模块版本不匹配 apply" fail
has "$(kv MULTIAPP_MSG)" '增强模块版本不匹配' && ok "增强模块版本不匹配 MSG 正确" \
  || bad "增强模块版本不匹配 MSG 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ ! -f "$DATA/multiapp.state" ] \
  && ok "增强模块版本不匹配 apply 零副作用" || bad "版本不匹配 apply 有副作用"
# 9d SI 版本未适配（不是 355）
reset_env
printf '999\n' > "$SIDIR/.server_version"
run_capture apply
[ "$RC" = 1 ] && assert_action_keys "SI 版本未适配 apply" fail
has "$(kv MULTIAPP_MSG)" 'SI 版本未适配' && ok "SI 版本未适配 MSG 正确" || bad "版本未适配 MSG 不对：$OUT"
[ "$(kv MULTIAPP_SI_VERSION)" = 999 ] && ok "SI 版本未适配：输出 SI_VERSION=999" || bad "SI_VERSION 不对：$OUT"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "SI 版本未适配：check unsupported" \
  || bad "版本未适配 check 不对：$OUT"
# 9e 缺文件 / 缺版本信息（新契约：文件 unknown → unsupported）
reset_env
rm -f "$SIBIN/daemon-v$V"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" 'SI 守护文件版本未知' \
  && ok "缺 daemon 文件：apply 拒绝并提示版本未知" || bad "缺 daemon 文件处理不对：$OUT"
reset_env
rm -f "$SIBIN/server-v$V.dex"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" 'SI 服务端文件版本未知' \
  && ok "缺 server 文件：apply 拒绝并提示版本未知" || bad "缺 server 文件处理不对：$OUT"
reset_env
rm -f "$SIDIR/.server_version"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" '未找到 SI 版本信息' \
  && ok "缺 SI 版本信息：apply 拒绝" || bad "缺版本信息处理不对：$OUT"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && [ "$(kv MULTIAPP_SI_VERSION)" = '?' ] \
  && ok "缺版本信息：check unsupported 且 SI_VERSION=?" || bad "缺版本信息 check 不对：$OUT"
# 9f 服务端/守护 sha 未知（文件大小对但内容未知）
reset_env
cp -f "$T/seed" "$SIBIN/server-v$V.dex"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" 'SI 服务端文件版本未知' \
  && ok "服务端 sha 未知：apply 拒绝" || bad "服务端 sha 未知处理不对：$OUT"
reset_env
cp -f "$T/seed" "$SIBIN/daemon-v$V"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" 'SI 守护文件版本未知' \
  && ok "守护 sha 未知：apply 拒绝" || bad "守护 sha 未知处理不对：$OUT"

# ---------- 10) 未知 sha：restore 普通失败、--force 用备份恢复 ----------
reset_env
set_unknown
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "未知 sha：check unsupported（不是 partial）" \
  || bad "未知 sha check 状态不对：$OUT"
has "$(kv MULTIAPP_MSG)" '文件版本未知' && ok "未知 sha：MSG 提示文件版本未知" \
  || bad "未知 sha MSG 不对：$OUT"
run_capture apply
[ "$RC" = 1 ] && assert_action_keys "未知 sha apply" fail
[ "$(server_sha)" = "$(sha_of "$T/seed")" ] && [ ! -f "$DATA/multiapp.state" ] \
  && [ ! -d "$DATA/multiapp-backup" ] && ok "未知 sha apply 零副作用" || bad "未知 sha apply 有副作用"
run_capture restore
[ "$RC" = 1 ] && assert_action_keys "未知 sha 无备份 restore" fail
has "$(kv MULTIAPP_MSG)" '还原失败' && ok "无备份 restore 失败提示" || bad "restore 失败 MSG 不对：$OUT"
# 10b 先 apply 建立备份，再破坏文件：普通 restore 失败、--force 成功
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 建立备份" || bad "prepare apply 失败：$OUT / $ERR"
set_unknown
run_capture restore
[ "$RC" = 1 ] && ok "文件未知时普通 restore 失败（真实差异）" || bad "普通 restore 竟然成功：$OUT"
assert_action_keys "普通 restore 未知文件" fail
[ "$(server_sha)" = "$(sha_of "$T/seed")" ] && [ -f "$DATA/multiapp.state" ] \
  && ok "普通 restore 失败后文件/marker 保留" || bad "普通 restore 失败后状态被改"
run_capture restore --force
[ "$RC" = 0 ] && ok "restore --force 有备份时成功" || bad "restore --force 失败：$OUT / $ERR"
assert_action_keys "restore --force" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "restore --force 从备份恢复两文件" \
  || bad "restore --force 未恢复（server=$(server_sha) daemon=$(daemon_sha)）"
[ ! -f "$DATA/multiapp.state" ] && ok "restore --force 删除 marker" || bad "restore --force 后 marker 仍在"

# 10c 无 marker（如 apply 写 marker 前中断）+ 当前版本 unknown + 备份有效：
#     手动 restore 视作 manual → strict=1，无 --force 仍拒绝；--force 用备份恢复。
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 建立备份" || bad "prepare apply 失败"
rm -f "$DATA/multiapp.state"
set_unknown
run_capture restore
[ "$RC" = 1 ] && ok "无 marker + unknown：普通 restore 仍拒绝（manual strict）" \
  || bad "无 marker 时普通 restore 竟然成功：$OUT"
run_capture restore --force
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "无 marker + unknown + 备份：restore --force 恢复" || bad "无 marker 时 --force 未恢复：$OUT"
[ ! -f "$DATA/multiapp.state" ] && ok "无 marker 的 --force 恢复后 marker 仍不存在" || bad "marker 被写回"

# ---------- 11) restore 不依赖门禁 ----------
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 开启" || bad "prepare apply 失败"
SDK=34; USERS='0 10'
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "门禁变化后 check unsupported" \
  || bad "门禁变化后 check 不对：$OUT"
run_capture restore
[ "$RC" = 0 ] && assert_action_keys "门禁失效后 restore" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "门禁失效后 restore 仍能还原" || bad "门禁失效后 restore 未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "门禁失效后 restore 清除 marker" || bad "门禁失效后 marker 仍在"

# ---------- 12) ensure --boot ----------
# 12a marker+原版 → 重打
reset_env
write_marker_file
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure 12a 退出码 0" || bad "ensure 12a 退出码 $RC"
[ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] \
  && ok "ensure 12a marker+原版 → 重新打补丁" || bad "ensure 12a 未重打"
run_capture check
[ "$(kv MULTIAPP_STATE)" = on ] && ok "ensure 12a 后 on" || bad "ensure 12a 后不是 on：$OUT"
# 12b marker+已补丁+current → 不动
reset_env
set_patched
write_marker_file
run_capture ensure --boot
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] \
  && ok "ensure 12b 不动已补丁文件" || bad "ensure 12b 改动了文件"
[ ! -d "$DATA/multiapp-backup" ] && ok "ensure 12b 未触发 apply（无备份）" || bad "ensure 12b 触发了 apply"
# 12c 无 marker+当前版本残留 → 还原
reset_env
set_patched
run_capture ensure --boot
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 12c 无 marker 残留自动还原" || bad "ensure 12c 未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 12c 不写 marker" || bad "ensure 12c 写了 marker"
# 12d marker + 门禁失效（其它用户）→ 自动关闭
reset_env
set_patched
write_marker_file
USERS='0 10'
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure 12d 退出码 0" || bad "ensure 12d 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 12d 门禁失效自动关闭并还原" || bad "ensure 12d 未自动关闭"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 12d 删除 marker" || bad "ensure 12d marker 仍在"
# 12e marker + SI 版本未适配（旧版本补丁残留）→ 自动关闭并还原旧版本文件
reset_env
set_foreign_residue
write_marker_file
printf '999\n' > "$SIDIR/.server_version"
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure 12e 退出码 0" || bad "ensure 12e 退出码 $RC"
[ "$(sha_of "$SIBIN/server-v$FV.dex")" = "$SERVER_ORIG_SHA" ] \
  && [ "$(sha_of "$SIBIN/daemon-v$FV")" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 12e SI 版本未适配 → 还原旧版本补丁残留" || bad "ensure 12e 未还原旧版本残留"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 12e 删除 marker" || bad "ensure 12e marker 仍在"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "ensure 12e 后 check unsupported（版本未适配）" \
  || bad "ensure 12e 后状态不对：$OUT"
# 12f 当前版本文件未知且无备份 → 保留 marker（自动关闭不完整）
reset_env
set_unknown
write_marker_file
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure 12f 退出码 0（不阻断开机）" || bad "ensure 12f 退出码 $RC"
[ "$(server_sha)" = "$(sha_of "$T/seed")" ] && ok "ensure 12f 未知文件未被强行改写" \
  || bad "ensure 12f 改写了未知文件"
[ -f "$DATA/multiapp.state" ] && ok "ensure 12f 恢复失败时保留 marker" || bad "ensure 12f marker 被误删（文件=$(ls "$DATA" 2>/dev/null | tr '\n' ' ')）"
# 12g 当前版本文件未知但有备份 → force 恢复并删 marker
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 建立备份" || bad "prepare apply 失败"
set_unknown
run_capture ensure --boot
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 12g 未知文件有备份 → force 恢复" || bad "ensure 12g 未恢复（server=$(server_sha) daemon=$(daemon_sha)）"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 12g 删除 marker" || bad "ensure 12g marker 仍在"

# ---------- 13) disable ----------
# 13a 已开启 → 还原
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 开启" || bad "prepare apply 失败"
run_capture disable
[ "$RC" = 0 ] && assert_action_keys "disable 已开启" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "disable 还原本版本补丁" || bad "disable 未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "disable 删除 marker" || bad "disable 后 marker 仍在"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "disable 输出 STATE=off" || bad "disable STATE 不对：$OUT"
# 13b 幂等：已关闭再 disable 不报错、不动文件
_s_sha=$(server_sha); _d_sha=$(daemon_sha)
run_capture disable
[ "$RC" = 0 ] && assert_action_keys "disable 幂等" ok
[ "$(server_sha)" = "$_s_sha" ] && [ "$(daemon_sha)" = "$_d_sha" ] && [ ! -f "$DATA/multiapp.state" ] \
  && ok "disable 幂等：文件/marker 不变" || bad "disable 幂等有副作用"
# 13c disable 不要求门禁
reset_env
set_patched
write_marker_file
SDK=34; USERS='0 10'
run_capture disable
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "门禁失效时 disable 仍能还原" || bad "门禁失效时 disable 失败：$OUT / $ERR"
[ ! -f "$DATA/multiapp.state" ] && ok "门禁失效时 disable 仍删 marker" || bad "disable marker 仍在"
# 13d 未知当前文件且无备份：disable 失败，退出码 1（让卸载流程能感知）、marker 保留
reset_env
write_marker_file
set_unknown
run_capture disable
[ "$RC" = 1 ] && ok "disable 未知文件：退出码 1（失败可被卸载流程感知）" || bad "disable 退出码 $RC"
assert_action_keys "disable 未知文件" fail
has "$(kv MULTIAPP_MSG)" '未知版本文件' && ok "disable 失败提示未知版本文件" || bad "disable 失败 MSG 不对：$OUT"
[ "$(server_sha)" = "$(sha_of "$T/seed")" ] && [ -f "$DATA/multiapp.state" ] \
  && ok "disable 失败时保留文件与 marker" || bad "disable 失败后状态被改"
# 13e 未知当前文件但有备份：disable --force 恢复
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 建立备份" || bad "prepare apply 失败"
set_unknown
run_capture disable --force
[ "$RC" = 0 ] && assert_action_keys "disable --force" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "disable --force 从备份恢复" || bad "disable --force 未恢复（server=$(server_sha) daemon=$(daemon_sha)）"
[ ! -f "$DATA/multiapp.state" ] && ok "disable --force 删除 marker" || bad "disable --force marker 仍在"
# 13f 无 SI 版本信息时 disable 仍可清 marker
reset_env
write_marker_file
rm -f "$SIDIR/.server_version"
run_capture disable
[ "$RC" = 0 ] && assert_action_keys "disable 缺版本信息" ok
[ "$(kv MULTIAPP_SI_VERSION)" = '?' ] && ok "disable 缺版本信息：SI_VERSION=?" || bad "SI_VERSION 不对：$OUT"
[ ! -f "$DATA/multiapp.state" ] && ok "disable 缺版本信息仍删除 marker" || bad "marker 仍在"

# ---------- 13g) strict/manual：SI 升级后自动关闭/手动还原都不动 SI 自己的 unknown 文件 ----------
# 场景：marker 记录 si=355（我们改过 355）、355 补丁残留在盘；SI 已升级到 999，
# server-v999.dex/daemon-v999 是 SI 自己的新文件（内容未知）。do_disable 依 marker.si
# 判断 strict：marker si≠当前 SIVER → strict=0 → 不把“当前版本 unknown”当我们的残留。
setup_upgraded() {
  reset_env
  set_patched                       # 355：旧版本补丁残留（应被反向还原）
  write_marker_file                 # marker si=355
  printf '999\n' > "$SIDIR/.server_version"
  cp -f "$T/seed" "$SIBIN/server-v999.dex" || exit 1
  cp -f "$T/seed" "$SIBIN/daemon-v999" || exit 1
}
setup_upgraded
run_capture ensure --boot
[ "$RC" = 0 ] && ok "SI 升级后 ensure --boot 退出码 0" || bad "SI 升级后 ensure 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "SI 升级后 ensure 反向还原旧版本(355)补丁残留" || bad "SI 升级后旧版本残留未还原"
[ "$(sha_of "$SIBIN/server-v999.dex")" = "$SEED_SHA" ] \
  && [ "$(sha_of "$SIBIN/daemon-v999")" = "$SEED_SHA" ] \
  && ok "SI 升级后 ensure 不动当前版本(999)的 SI 自有 unknown 文件" \
  || bad "SI 升级后 ensure 误动了 SI 自己的当前版本文件"
[ ! -f "$DATA/multiapp.state" ] && ok "SI 升级后 ensure 删除 marker" || bad "SI 升级后 marker 仍在"
setup_upgraded
run_capture restore
[ "$RC" = 0 ] && ok "SI 升级后 restore 退出码 0" || bad "SI 升级后 restore 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "SI 升级后 restore 还原旧版本(355)补丁残留" || bad "SI 升级后 restore 未还原旧版本残留"
[ "$(sha_of "$SIBIN/server-v999.dex")" = "$SEED_SHA" ] \
  && ok "SI 升级后 restore 不动当前版本 SI 自有文件" || bad "SI 升级后 restore 误动当前版本文件"
[ ! -f "$DATA/multiapp.state" ] && ok "SI 升级后 restore 删除 marker" || bad "SI 升级后 restore 后 marker 仍在"
setup_upgraded
run_capture disable
[ "$RC" = 0 ] && ok "SI 升级后 disable 退出码 0" || bad "SI 升级后 disable 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] \
  && [ "$(sha_of "$SIBIN/daemon-v999")" = "$SEED_SHA" ] \
  && ok "SI 升级后 disable 只还原旧版本残留、不动当前版本文件" \
  || bad "SI 升级后 disable 行为不对"
[ ! -f "$DATA/multiapp.state" ] && ok "SI 升级后 disable 删除 marker" || bad "SI 升级后 disable marker 仍在"

# ---------- 13i) restore/disable 的 SI 重启失败契约 ----------
# 失败注入沿用既有 SI_TEST 钩子：SKIP_RESTART 置空走真实启停路径，再移除 $ZM/starter，
# 让 start_si 在“starter missing”分支立即失败（不会进入 20 秒 daemon 等待）。
# 13i-1 重启正常（测试跳过）时 restore 必须仍 ok/rc0（成功路径不回归）。
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：restore 重启成功对照 apply" || bad "prepare apply 失败：$OUT / $ERR"
run_capture restore
[ "$RC" = 0 ] && assert_action_keys "restore 重启正常" ok
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "restore 重启正常：两文件已还原" || bad "restore 重启正常：文件未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "restore 重启正常：删除 marker" || bad "restore 重启正常：marker 仍在"
# 13i-2 文件还原成功但 SI 重启失败：不能假成功（SCR-02），须 fail/rc1 + 明确 MSG。
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：restore 重启失败用例 apply" || bad "prepare apply 失败：$OUT / $ERR"
_sk_save=$SKIPR; SKIPR=''
rm -f "$ZM/starter"
run_capture restore
SKIPR=$_sk_save
[ "$RC" = 1 ] && ok "restore 重启失败：退出码 1" || bad "restore 重启失败退出码 $RC（应为 1）：$OUT"
[ "$(kv MULTIAPP_RESULT)" = fail ] && assert_action_keys "restore 重启失败" fail \
  || bad "restore 重启失败：RESULT 不是 fail（$(kv MULTIAPP_RESULT)）"
if has "$(kv MULTIAPP_MSG)" '文件已还原' && has "$(kv MULTIAPP_MSG)" 'SI 重启失败'; then
  ok "restore 重启失败：MSG 说明文件已还原且 SI 重启失败"
else
  bad "restore 重启失败 MSG 不对：$(kv MULTIAPP_MSG)"
fi
has "$(kv MULTIAPP_MSG)" '请重启手机' && ok "restore 重启失败：MSG 提示重启手机" \
  || bad "restore 重启失败 MSG 缺重启提示：$(kv MULTIAPP_MSG)"
has "$(kv MULTIAPP_MSG)" '手动启动 SI' && ok "restore 重启失败：MSG 给出手动启动兜底" \
  || bad "restore 重启失败 MSG 缺手动启动兜底：$(kv MULTIAPP_MSG)"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "restore 重启失败：文件仍已还原（失败不代表回滚）" || bad "restore 重启失败：文件未还原"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "restore 重启失败：输出 STATE=off" \
  || bad "restore 重启失败 STATE 不对：$OUT"
grep -q 'disable: start SI failed' "$T/multiapp.log" 2>/dev/null \
  && ok "restore 重启失败：日志记录 start SI failed" \
  || bad "restore 重启失败：日志缺 start SI failed"
# 13i-3 对照：同样失败注入下 disable 本来就是 fail/rc1，restore 现在与之一致。
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：disable 重启失败对照 apply" || bad "prepare apply 失败：$OUT / $ERR"
_sk_save=$SKIPR; SKIPR=''
rm -f "$ZM/starter"
run_capture disable
SKIPR=$_sk_save
[ "$RC" = 1 ] && [ "$(kv MULTIAPP_RESULT)" = fail ] \
  && ok "对照：disable 重启失败仍 fail/rc1" || bad "disable 重启失败语义不对：RC=$RC $OUT"

# ---------- 14) busy / 锁 ----------
# 14a 活动锁：apply/restore busy 且输出 RESULT+10 键；disable 只输出 RESULT
reset_env
make_lock "$$" "$(date +%s)" "$BOOTID"
run_capture apply
[ "$RC" = 2 ] && ok "活动锁：apply 退出码 2" || bad "活动锁 apply 退出码 $RC"
assert_action_keys "活动锁 apply busy" busy
run_capture restore
[ "$RC" = 2 ] && ok "活动锁：restore 退出码 2" || bad "活动锁 restore 退出码 $RC"
assert_action_keys "活动锁 restore busy" busy
run_capture disable
[ "$RC" = 2 ] && [ "$(kv MULTIAPP_RESULT)" = busy ] \
  && ok "活动锁：disable 退出码 2 且 RESULT=busy" || bad "活动锁 disable 不对：$OUT"
write_marker_file
set_patched
run_capture ensure --boot
[ "$RC" = 0 ] && [ "$(server_sha)" = "$SERVER_PATCH_SHA" ] \
  && ok "活动锁：ensure 仍退出 0 且不改文件" || bad "活动锁 ensure 动了文件"
# 14b 陈旧锁：死 pid 可抢占
reset_env
make_lock 999999 "$(date +%s)" "$BOOTID"
run_capture apply
[ "$RC" = 0 ] && ok "死 pid 陈旧锁：apply 抢占成功" || bad "死 pid 陈旧锁未抢占：$OUT"
[ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && ok "死 pid 陈旧锁：补丁已写入" || bad "死 pid 陈旧锁未打补丁"
[ ! -d "$DATA/.si-multiapp.lock" ] && ok "动作结束释放锁" || bad "锁未释放"
# 14c 陈旧锁：超时（>600s）可抢占
reset_env
make_lock "$$" "$(( $(date +%s) - 700 ))" "$BOOTID"
run_capture apply
[ "$RC" = 0 ] && ok "超时陈旧锁：apply 抢占成功" || bad "超时陈旧锁未抢占：$OUT"
# 14d 陈旧锁：boot 不符可抢占
reset_env
make_lock "$$" "$(date +%s)" "old-boot-id"
run_capture apply
[ "$RC" = 0 ] && ok "boot 不符陈旧锁：apply 抢占成功" || bad "boot 不符未抢占：$OUT"
# 14e 动作期间锁 info 含 pid/ts/boot，且 boot 与 /proc 一致
reset_env
run_ma apply >"$T/bg.out" 2>"$T/bg.err" &
BG_PID=$!
_i=0
while [ "$_i" -lt 100 ] && [ ! -f "$DATA/.si-multiapp.lock/info" ]; do
  sleep 0.1; _i=$((_i + 1))
done
[ -f "$DATA/.si-multiapp.lock/info" ] && ok "apply 期间锁 info 存在" || bad "apply 期间未看到锁"
grep -q '^pid=[0-9][0-9]*$' "$DATA/.si-multiapp.lock/info" 2>/dev/null \
  && ok "锁 info 含数字 pid" || bad "锁 info 缺 pid"
grep -q '^ts=[0-9][0-9]*$' "$DATA/.si-multiapp.lock/info" 2>/dev/null \
  && ok "锁 info 含数字 ts" || bad "锁 info 缺 ts"
grep -qxF "boot=$BOOTID" "$DATA/.si-multiapp.lock/info" 2>/dev/null \
  && ok "锁 info 含当前 boot_id" || bad "锁 info boot 不对：$(cat "$DATA/.si-multiapp.lock/info" 2>/dev/null)"
wait "$BG_PID"; _bg_rc=$?
BG_PID=''
[ "$_bg_rc" = 0 ] && ok "后台 apply 完成退出码 0" || bad "后台 apply 退出码 $_bg_rc"
[ ! -d "$DATA/.si-multiapp.lock" ] && ok "后台 apply 结束后释放锁" || bad "后台 apply 后锁仍在"

# ---------- 15) status / 未知子命令 ----------
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：status 前 apply 开启" || bad "prepare apply 失败"
run_capture status
[ "$RC" = 0 ] && ok "status 退出码 0" || bad "status 退出码 $RC"
has "$OUT" '多开支持：on' && ok "status 输出含“多开支持：on”" || bad "status 输出不对：$OUT"
has "$OUT" 'users 0,999' && ok "status 输出含 users 列表" || bad "status 未输出 users：$OUT"
run_capture bogus
[ "$RC" = 2 ] && ok "未知子命令退出码 2" || bad "未知子命令退出码 $RC"
has_err '用法' && ok "未知子命令 stderr 打用法（含 disable）" || bad "未知子命令无用法：$ERR"
has "$ERR" 'disable' && ok "用法提示包含 disable 动作" || bad "用法提示缺 disable：$ERR"

# ---------- 16) uninstall.sh 决策：多行 check 输出里 APPLIED=1 也能触发还原 ----------
# R1b O4 回归：旧实现 case 模式少了前导 *，APPLIED 不在首行时永远不命中。
mkdir -p "$T/fakemod/scripts" "$T/ulog" || exit 1
cat > "$T/fakemod/scripts/si-multiapp.sh" <<'EOF'
#!/bin/sh
case "$1" in
  check)
    if [ -f "$UEMPTY" ]; then exit 0; fi
    if [ -f "$UFLAG" ]; then
      cat <<'EOC'
MULTIAPP_STATE=off
MULTIAPP_APPLIED=0
MULTIAPP_SERVER=original
MULTIAPP_DAEMON=original
EOC
    else
      cat <<'EOC'
MULTIAPP_STATE=on
MULTIAPP_APPLIED=1
MULTIAPP_SERVER=patched
MULTIAPP_DAEMON=patched
EOC
    fi
    ;;
  disable)
    printf '%s\n' "$*" >> "$ULOG/disable.log"
    : > "$UFLAG"
    ;;
esac
exit 0
EOF
chmod 755 "$T/fakemod/scripts/si-multiapp.sh"
ULOG=$T/ulog; UFLAG=$T/ulog/off.flag
T_UDATA=$T/udata; T_UDATA2=$T/udata2
mkdir -p "$T_UDATA" "$T_UDATA2"
rm -f "$UFLAG" "$ULOG/disable.log"
SI_TEST=1 SI_MOD="$T/fakemod" SI_DATA="$T_UDATA" ULOG="$ULOG" UFLAG="$UFLAG" \
  sh uninstall.sh >"$T/uni.out" 2>"$T/uni.err"
has "$(cat "$ULOG/disable.log" 2>/dev/null)" '--force' \
  && ok "uninstall：多行输出中 APPLIED=1 触发 disable --force（O4 回归）" \
  || bad "uninstall 未触发 disable：$(cat "$T/uni.out" 2>/dev/null)"
[ ! -d "$T_UDATA" ] && ok "uninstall 成功还原后清理运行期数据目录" \
  || bad "uninstall 后数据目录仍在：$(ls -A "$T_UDATA" 2>/dev/null)"
# clean 态：不调用 disable，也不删数据目录以外的动作
rm -f "$UFLAG" "$ULOG/disable.log"
mkdir -p "$T_UDATA2"
: > "$UFLAG"   # check 直接报 off/original
SI_TEST=1 SI_MOD="$T/fakemod" SI_DATA="$T_UDATA2" ULOG="$ULOG" UFLAG="$UFLAG" \
  sh uninstall.sh >"$T/uni2.out" 2>"$T/uni2.err"
[ ! -s "$ULOG/disable.log" ] && ok "uninstall：clean 态不触发 disable" \
  || bad "uninstall clean 态仍调用 disable：$(cat "$ULOG/disable.log" 2>/dev/null)"
[ ! -d "$T_UDATA2" ] && ok "uninstall clean 态仍清理数据目录" || bad "uninstall clean 态数据目录仍在"

# check 输出不可用（空）且有原版备份：保守保留 multiapp-backup（R2 O5 回归）
T_UDATA3=$T/udata3; UEMPTY=$T/ulog/empty.flag
mkdir -p "$T_UDATA3/multiapp-backup" || exit 1
: > "$T_UDATA3/multiapp-backup/server-v355.dex.orig"
: > "$UEMPTY"
rm -f "$UFLAG" "$ULOG/disable.log"
SI_TEST=1 SI_MOD="$T/fakemod" SI_DATA="$T_UDATA3" ULOG="$ULOG" UFLAG="$UFLAG" UEMPTY="$UEMPTY" \
  sh uninstall.sh >"$T/uni3.out" 2>"$T/uni3.err"
[ -f "$T_UDATA3/multiapp-backup/server-v355.dex.orig" ] \
  && ok "uninstall：check 输出不可用时保守保留 multiapp-backup（O5 回归）" \
  || bad "uninstall 误删原版备份：$(cat "$T/uni3.out" 2>/dev/null)"
has "$(cat "$T/uni3.out" 2>/dev/null)" '保守保留' && ok "uninstall：保留备份时打印提示" \
  || bad "uninstall 保留备份无提示：$(cat "$T/uni3.out" 2>/dev/null)"
rm -f "$UEMPTY"

echo
[ "$fail" = 0 ] && { echo "multiapp.test: PASS"; exit 0; }
echo "multiapp.test: FAIL"; exit 1

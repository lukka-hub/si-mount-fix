#!/system/bin/sh
# si-multiapp.sh 宿主机单测：check/apply/restore/ensure（SI_TEST 小样本夹具）
#
# 覆盖：
#   0) 静态：动作/输出键/测试钩子/小样本常量在位（防脚本改名后测试静默通过）
#   1) check：输出键完整与顺序；off（SDK 37 需 server 补丁、SDK 36 server 不补）
#   2) apply：off→on；文件 sha=补丁版、marker、两份备份、RESULT/STATE、退出码 0
#   3) 重复 apply 幂等：sha/备份数不变、RESULT=ok
#   4) restore：on→off；文件还原、marker 删除、退出码 0
#   5) SDK 36：server 不需要补丁（n/a、仅 daemon 备份），restore 后 off
#   6) 无 marker 但补丁残留 → partial；restore 清理
#   7) unsupported（SDK 34 / 其它用户 / 增强模块版本不匹配 / 缺文件/版本信息）：
#      apply 拒绝且不改文件
#   8) 未知 sha：apply 拒绝（不改文件）；restore 失败（无可用备份）
#   9) restore --force：文件未知但有备份时整份恢复
#  10) ensure --boot 四态：marker+原版→重打；marker+已补丁+current→不动；
#      无 marker+补丁残留→还原；门禁失效→自动关闭
#  11) restore 不依赖门禁：用户组合/SDK 变化后仍能还原
#  12) busy/退出码：锁被占 apply/restore=2、ensure 仍 0；未知子命令=2；status=0 一行
#
# 夹具：64 字节小文件扮演 server/daemon；偏移/补丁字节用 SI_MULTIAPP_* 钩子覆盖。
# 补丁字节在夹具里用 printf %b 的八进制转义生成（与脚本 printf "$fmt" 的格式串同源，
# 如 '\377'）；不依赖 python/perl，宿主机 sh 下可跑。
#
# 用法：sh tools/multiapp.test.sh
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
cleanup() { rm -rf "$T"; }
trap cleanup EXIT INT TERM HUP
mkdir -p "$DATA" "$SIBIN" "$ZM" || exit 1

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
sha_of() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
put_bytes() {   # $1=file $2=printf 格式串（%b 解释八进制转义） $3=offset
  printf '%b' "$2" | dd of="$1" bs=1 seek="$3" conv=notrunc 2>/dev/null
}

# ---- 夹具常量：64 字节文件的偏移与补丁字节 -----------------------------------
V=355            # 夹具 SI 版本号：脚本要求 .server_version 为纯数字，任意值即可
SZ=64            # 夹具文件大小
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
SDK=37; USERS='0 999'; RF=current; SKIPR=1
OUT=; ERR=; RC=0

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

# ---- 环境构造 / 运行 ---------------------------------------------------------
write_props() {   # $1=own siPatchVersion $2=own code $3=SI version $4=SI code（省略=匹配）
  _opv=${1:-vTEST}; _opc=${2:-1}; _spv=${3:-vTEST}; _spc=${4:-1}
  printf 'id=si-mount-fix\nversion=vTEST\nversionCode=1\nsiPatchVersion=%s\nsiPatchVersionCode=%s\n' \
    "$_opv" "$_opc" > "$OWN"
  printf 'id=zygisk-storage-isolation\nname=SI\nversion=%s\nversionCode=%s\n' \
    "$_spv" "$_spc" > "$SIMOD"
}
reset_env() {   # 干净环境：原版两文件 + 匹配 props + 默认门禁；无 marker/备份
  rm -rf "$DATA" "$SIDIR" "$ZM"
  mkdir -p "$DATA" "$SIBIN" "$ZM" || exit 1
  printf 'id=si-mount-fix\n' > "$OWN"
  write_props
  printf '%s\n' "$V" > "$SIDIR/.server_version"
  cp -f "$T/server.orig" "$SIBIN/server-v$V.dex" || exit 1
  cp -f "$T/daemon.orig" "$SIBIN/daemon-v$V" || exit 1
  SDK=37; USERS='0 999'; RF=current; SKIPR=1
}
set_patched() {
  cp -f "$T/server.patched" "$SIBIN/server-v$V.dex" || exit 1
  cp -f "$T/daemon.patched" "$SIBIN/daemon-v$V" || exit 1
}
set_unknown() {
  cp -f "$T/seed" "$SIBIN/server-v$V.dex" || exit 1
  cp -f "$T/seed" "$SIBIN/daemon-v$V" || exit 1
}
write_marker_file() {   # 模拟“上次开启成功”留下的开关记录
  printf 'v1\napplied=1\nsdk=37\nsi=%s\nts=0\n' "$V" > "$DATA/multiapp.state"
}
backup_count() { ls -1 "$DATA/multiapp-backup" 2>/dev/null | wc -l | tr -d ' '; }
server_sha() { sha_of "$SIBIN/server-v$V.dex"; }
daemon_sha() { sha_of "$SIBIN/daemon-v$V"; }

run_ma() {
  SI_TEST=1 \
  SI_MULTIAPP_DATA="$DATA" \
  SI_MULTIAPP_SI_DIR="$SIDIR" \
  SI_MULTIAPP_SI_BIN="$SIBIN" \
  SI_MULTIAPP_ZM="$ZM" \
  SI_MULTIAPP_OWN_PROP="$OWN" \
  SI_MULTIAPP_SI_MODULE_PROP="$SIMOD" \
  SI_MULTIAPP_SDK="$SDK" \
  SI_MULTIAPP_USERS="$USERS" \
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
run_capture() {
  run_ma "$@" >"$T/out" 2>"$T/err"
  RC=$?
  OUT=$(cat "$T/out" 2>/dev/null)
  ERR=$(cat "$T/err" 2>/dev/null)
}
kv() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | head -1; }
has_err() { has "$ERR" "$1"; }

CHECK_KEYS="MULTIAPP_STATE MULTIAPP_APPLIED MULTIAPP_SDK MULTIAPP_SI_VERSION MULTIAPP_SERVER MULTIAPP_DAEMON MULTIAPP_RUNTIME MULTIAPP_SERVER_PATCH_NEEDED MULTIAPP_MSG "

# ---------- 0) 静态：脚本接口/输出键/测试钩子/夹具常量在位 ----------
[ -f "$SCRIPT" ] && ok "脚本存在：$SCRIPT" || bad "脚本不存在：$SCRIPT"
_static_bad=""
for _h in SI_MULTIAPP_DATA SI_MULTIAPP_SI_DIR SI_MULTIAPP_SI_BIN SI_MULTIAPP_ZM \
          SI_MULTIAPP_OWN_PROP SI_MULTIAPP_SI_MODULE_PROP SI_MULTIAPP_SDK SI_MULTIAPP_USERS \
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
[ -z "$_static_bad" ] && ok "脚本保留全部 SI_MULTIAPP_* 测试钩子" \
  || bad "脚本缺少测试钩子：$_static_bad"
_static_bad=""
for _c in SERVER_SIZE SERVER_ORIG_SHA SERVER_PATCH_SHA DAEMON_SIZE DAEMON_ORIG_SHA DAEMON_PATCH_SHA \
          SERVER_BODY_OFF DAEMON_BR_OFF DAEMON_CAVE_OFF SERVER_FWD_BODY SERVER_REV_BODY \
          SERVER_FWD_HDR SERVER_REV_HDR DAEMON_FWD_BR DAEMON_REV_BR DAEMON_FWD_CAVE DAEMON_REV_CAVE; do
  grep -q "^$_c=" "$SCRIPT" 2>/dev/null || _static_bad="$_static_bad $_c"
done
[ -z "$_static_bad" ] && ok "脚本保留小样本覆盖常量（大小/sha/偏移/补丁字节）" \
  || bad "脚本缺少常量：$_static_bad"
_static_bad=""
for _a in 'check)' 'status)' 'apply)' 'restore)' 'ensure)'; do
  grep -qF "$_a" "$SCRIPT" 2>/dev/null || _static_bad="$_static_bad $_a"
done
[ -z "$_static_bad" ] && ok "脚本提供 check/status/apply/restore/ensure 五个动作" \
  || bad "脚本缺少动作：$_static_bad"
grep -q 'LC_ALL=C' "$SCRIPT" && ok "脚本固定 LC_ALL=C（输出可解析）" || bad "脚本缺少 LC_ALL=C"

# ---------- 1) check：输出键完整与 off 态 ----------
reset_env
run_capture check
[ "$RC" = 0 ] && ok "check 退出码 0" || bad "check 退出码 $RC（应为 0）：$ERR"
_keys=$(printf '%s\n' "$OUT" | sed -n 's/^\(MULTIAPP_[A-Z_][A-Z_]*\)=.*/\1/p' | tr '\n' ' ')
[ "$_keys" = "$CHECK_KEYS" ] && ok "check 输出 9 个键且顺序完整" \
  || bad "check 输出键不对：[$_keys]"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "check off 态：MULTIAPP_STATE=off" || bad "STATE 不是 off：$OUT"
[ "$(kv MULTIAPP_APPLIED)" = 0 ] && ok "check off 态：MULTIAPP_APPLIED=0" || bad "APPLIED 不是 0：$OUT"
[ "$(kv MULTIAPP_SDK)" = 37 ] && ok "check 读 SDK=37（SI_MULTIAPP_SDK 钩子）" || bad "SDK 不对：$OUT"
[ "$(kv MULTIAPP_SI_VERSION)" = "$V" ] && ok "check 读 SI 版本=$V（.server_version）" || bad "SI_VERSION 不对：$OUT"
[ "$(kv MULTIAPP_SERVER)" = original ] && ok "check off 态：SERVER=original" || bad "SERVER 不是 original：$OUT"
[ "$(kv MULTIAPP_DAEMON)" = original ] && ok "check off 态：DAEMON=original" || bad "DAEMON 不是 original：$OUT"
[ "$(kv MULTIAPP_RUNTIME)" = current ] && ok "check：RUNTIME=current（RUNTIME_FORCE 钩子）" || bad "RUNTIME 不对：$OUT"
[ "$(kv MULTIAPP_SERVER_PATCH_NEEDED)" = 1 ] && ok "SDK 37 时 SERVER_PATCH_NEEDED=1" \
  || bad "SERVER_PATCH_NEEDED 不是 1：$OUT"
printf '%s\n' "$OUT" | grep -q '^MULTIAPP_MSG=$' && ok "off 态 MULTIAPP_MSG 为空行（键存在）" \
  || bad "off 态缺少空 MULTIAPP_MSG 行：$OUT"
SDK=36
run_capture check
[ "$RC" = 0 ] && ok "SDK 36 check 退出码 0" || bad "SDK 36 check 退出码 $RC"
[ "$(kv MULTIAPP_SDK)" = 36 ] && ok "SDK 36：MULTIAPP_SDK=36" || bad "SDK 36 值不对：$OUT"
[ "$(kv MULTIAPP_SERVER)" = n/a ] && ok "SDK 36：SERVER=n/a（不需要 server 补丁）" \
  || bad "SDK 36 SERVER 不是 n/a：$OUT"
[ "$(kv MULTIAPP_SERVER_PATCH_NEEDED)" = 0 ] && ok "SDK 36：SERVER_PATCH_NEEDED=0" \
  || bad "SDK 36 SERVER_PATCH_NEEDED 不是 0：$OUT"
RF=stale
run_capture check
[ "$(kv MULTIAPP_RUNTIME)" = stale ] && ok "RUNTIME_FORCE=stale 时 check RUNTIME=stale" \
  || bad "RUNTIME_FORCE=stale 不生效：$OUT"
RF=current

# ---------- 2) apply：off→on ----------
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "apply 退出码 0" || bad "apply 退出码 $RC（应为 0）：$OUT / $ERR"
[ "$(kv MULTIAPP_RESULT)" = ok ] && ok "apply 输出 MULTIAPP_RESULT=ok" || bad "apply RESULT 不是 ok：$OUT"
[ "$(kv MULTIAPP_STATE)" = on ] && ok "apply 后 STATE=on" || bad "apply 后 STATE 不是 on：$OUT"
[ "$(kv MULTIAPP_APPLIED)" = 1 ] && ok "apply 后 APPLIED=1" || bad "apply 后 APPLIED 不是 1：$OUT"
_a_keys=$(printf '%s\n' "$OUT" | sed -n 's/^\(MULTIAPP_[A-Z_][A-Z_]*\)=.*/\1/p' | tr '\n' ' ')
[ "$_a_keys" = "MULTIAPP_RESULT $CHECK_KEYS" ] && ok "apply 输出 MULTIAPP_RESULT + check 9 键齐全" \
  || bad "apply 输出键不全：[$_a_keys]"
[ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && ok "apply 后 server 文件 sha=补丁版" \
  || bad "server sha 不对：$(server_sha) != $SERVER_PATCH_SHA"
[ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] && ok "apply 后 daemon 文件 sha=补丁版" \
  || bad "daemon sha 不对：$(daemon_sha) != $DAEMON_PATCH_SHA"
[ -f "$DATA/multiapp.state" ] && ok "apply 写开关 marker" || bad "apply 没写 marker"
grep -q '^applied=1$' "$DATA/multiapp.state" 2>/dev/null && ok "marker 记录 applied=1" \
  || bad "marker 内容不对：$(cat "$DATA/multiapp.state" 2>/dev/null)"
grep -q "^sdk=37$" "$DATA/multiapp.state" 2>/dev/null && ok "marker 记录 sdk=37" \
  || bad "marker 没记 SDK"
grep -q "^si=$V$" "$DATA/multiapp.state" 2>/dev/null && ok "marker 记录 SI 版本" \
  || bad "marker 没记 SI 版本"
[ "$(backup_count)" = 2 ] && ok "apply 备份两份原版（server+daemon）" \
  || bad "备份数不对：$(backup_count)"
[ "$(sha_of "$DATA/multiapp-backup/server-v$V.dex.orig" 2>/dev/null)" = "$SERVER_ORIG_SHA" ] \
  && ok "server 备份内容=原版 sha" || bad "server 备份内容的 sha 不对"
[ "$(sha_of "$DATA/multiapp-backup/daemon-v$V.orig" 2>/dev/null)" = "$DAEMON_ORIG_SHA" ] \
  && ok "daemon 备份内容=原版 sha" || bad "daemon 备份内容的 sha 不对"
run_capture check
[ "$(kv MULTIAPP_STATE)" = on ] && ok "重新 check 仍 on" || bad "apply 后 check 不是 on：$OUT"
[ "$(kv MULTIAPP_SERVER)" = patched ] && ok "check SERVER=patched" || bad "SERVER 不是 patched：$OUT"
[ "$(kv MULTIAPP_DAEMON)" = patched ] && ok "check DAEMON=patched" || bad "DAEMON 不是 patched：$OUT"

# ---------- 3) 重复 apply 幂等 ----------
_s_sha=$(server_sha); _d_sha=$(daemon_sha); _bn=$(backup_count)
run_capture apply
[ "$RC" = 0 ] && ok "重复 apply 退出码 0（幂等）" || bad "重复 apply 退出码 $RC：$OUT / $ERR"
[ "$(kv MULTIAPP_RESULT)" = ok ] && ok "重复 apply RESULT=ok" || bad "重复 apply RESULT 不对：$OUT"
[ "$(server_sha)" = "$_s_sha" ] && [ "$(daemon_sha)" = "$_d_sha" ] \
  && ok "重复 apply 文件 sha 不变" || bad "重复 apply 改动了文件"
[ "$(backup_count)" = "$_bn" ] && ok "重复 apply 备份数不变（$_bn）" || bad "重复 apply 备份数变了"
[ -f "$DATA/multiapp.state" ] && ok "重复 apply 后 marker 仍在" || bad "重复 apply 后 marker 丢了"

# ---------- 4) restore：on→off ----------
run_capture restore
[ "$RC" = 0 ] && ok "restore 退出码 0" || bad "restore 退出码 $RC：$OUT / $ERR"
[ "$(kv MULTIAPP_RESULT)" = ok ] && ok "restore 输出 MULTIAPP_RESULT=ok" || bad "restore RESULT 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && ok "restore 后 server 恢复原版 sha" \
  || bad "server 未恢复：$(server_sha)"
[ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] && ok "restore 后 daemon 恢复原版 sha" \
  || bad "daemon 未恢复：$(daemon_sha)"
[ ! -f "$DATA/multiapp.state" ] && ok "restore 删除 marker" || bad "restore 后 marker 仍在"
[ "$(kv MULTIAPP_STATE)" = off ] && ok "restore 输出 STATE=off" || bad "restore STATE 不是 off：$OUT"
_r_keys=$(printf '%s\n' "$OUT" | sed -n 's/^\(MULTIAPP_[A-Z_][A-Z_]*\)=.*/\1/p' | tr '\n' ' ')
[ "$_r_keys" = "MULTIAPP_RESULT $CHECK_KEYS" ] && ok "restore 输出 MULTIAPP_RESULT + check 9 键齐全" \
  || bad "restore 输出键不全：[$_r_keys]"
run_capture check
[ "$(kv MULTIAPP_STATE)" = off ] && [ "$(kv MULTIAPP_APPLIED)" = 0 ] \
  && ok "restore 后 check off/APPLIED=0" || bad "restore 后 check 状态不对：$OUT"

# ---------- 5) SDK 36：server 不需要补丁 ----------
reset_env
SDK=36
run_capture apply
[ "$RC" = 0 ] && ok "SDK 36 apply 退出码 0" || bad "SDK 36 apply 退出码 $RC：$OUT / $ERR"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && ok "SDK 36 apply 不动 server 文件" \
  || bad "SDK 36 改了 server 文件"
[ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] && ok "SDK 36 apply 只补 daemon" \
  || bad "SDK 36 daemon sha 不对：$(daemon_sha)"
[ "$(kv MULTIAPP_SERVER)" = n/a ] && ok "SDK 36 apply 输出 SERVER=n/a" || bad "SDK 36 SERVER 不对：$OUT"
[ "$(kv MULTIAPP_STATE)" = on ] && ok "SDK 36 apply 后 STATE=on" || bad "SDK 36 STATE 不对：$OUT"
[ "$(backup_count)" = 1 ] && ok "SDK 36 只备份 daemon 一份" || bad "SDK 36 备份数不对：$(backup_count)"
run_capture restore
[ "$RC" = 0 ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] && [ "$(server_sha)" = "$SERVER_ORIG_SHA" ] \
  && ok "SDK 36 restore 恢复两文件并退出 0" || bad "SDK 36 restore 失败：$OUT / $ERR"
[ ! -f "$DATA/multiapp.state" ] && ok "SDK 36 restore 删除 marker" || bad "SDK 36 restore 后 marker 仍在"

# ---------- 6) 无 marker 但补丁残留 → partial；restore 清理 ----------
reset_env
set_patched
run_capture check
[ "$(kv MULTIAPP_STATE)" = partial ] && ok "无 marker+补丁残留 → STATE=partial" \
  || bad "残留态不是 partial：$OUT"
has "$(kv MULTIAPP_MSG)" '未记录的补丁残留' && ok "partial 提示“检测到未记录的补丁残留”" \
  || bad "partial MSG 不对：$OUT"
[ "$(kv MULTIAPP_APPLIED)" = 0 ] && ok "partial 态 APPLIED=0（没有 marker）" || bad "partial APPLIED 不对：$OUT"
run_capture restore
[ "$RC" = 0 ] && ok "残留态 restore 退出码 0" || bad "残留态 restore 退出码 $RC：$OUT / $ERR"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "残留态 restore 用反向字节还原两文件" || bad "残留态 restore 未还原"
run_capture check
[ "$(kv MULTIAPP_STATE)" = off ] && ok "残留清理后 STATE=off" || bad "清理后不是 off：$OUT"

# ---------- 7) unsupported：apply 拒绝且不改文件 ----------
# 7a SDK 34
reset_env
SDK=34
_b_s=$(server_sha); _b_d=$(daemon_sha)
run_capture apply
[ "$RC" = 1 ] && ok "SDK 34 apply 拒绝（退出码 1）" || bad "SDK 34 apply 退出码 $RC（应 1）"
[ "$(kv MULTIAPP_RESULT)" = fail ] && ok "SDK 34 apply RESULT=fail" || bad "SDK 34 RESULT 不对：$OUT"
has "$(kv MULTIAPP_MSG)" '系统版本不支持' && ok "SDK 34 提示“系统版本不支持”" || bad "SDK 34 MSG 不对：$OUT"
[ "$(server_sha)" = "$_b_s" ] && [ "$(daemon_sha)" = "$_b_d" ] && [ ! -f "$DATA/multiapp.state" ] \
  && [ ! -d "$DATA/multiapp-backup" ] \
  && ok "SDK 34 apply 不改文件/不写 marker/不建备份" || bad "SDK 34 apply 有副作用"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "SDK 34 check STATE=unsupported" \
  || bad "SDK 34 STATE 不是 unsupported：$OUT"
# 7b 其它用户
reset_env
USERS='0 10'
run_capture apply
[ "$RC" = 1 ] && ok "存在其它用户时 apply 拒绝（退出码 1）" || bad "其它用户 apply 退出码 $RC"
has "$(kv MULTIAPP_MSG)" '检测到其它用户' && ok "其它用户提示正确" || bad "其它用户 MSG 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && [ -d "$DATA" ] && [ ! -f "$DATA/multiapp.state" ] \
  && ok "其它用户 apply 不改文件/不写 marker" || bad "其它用户 apply 有副作用"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "其它用户 check STATE=unsupported" \
  || bad "其它用户 STATE 不是 unsupported：$OUT"
# 7c 增强模块版本不匹配
reset_env
write_props vTEST 1 vOTHER 1
run_capture apply
[ "$RC" = 1 ] && ok "增强模块版本不匹配时 apply 拒绝（退出码 1）" || bad "版本不匹配 apply 退出码 $RC"
has "$(kv MULTIAPP_MSG)" '增强模块版本不匹配' && ok "版本不匹配提示正确" || bad "版本不匹配 MSG 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ ! -f "$DATA/multiapp.state" ] \
  && ok "版本不匹配 apply 不改文件/不写 marker" || bad "版本不匹配 apply 有副作用"
# 7d 缺文件 / 缺版本信息
reset_env
rm -f "$SIBIN/daemon-v$V"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" '缺少 SI 守护文件' \
  && ok "缺 daemon 文件时 apply 拒绝并提示" || bad "缺 daemon 文件处理不对：$OUT"
reset_env
rm -f "$SIBIN/server-v$V.dex"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" '缺少 SI 服务端文件' \
  && ok "缺 server 文件时 apply 拒绝并提示" || bad "缺 server 文件处理不对：$OUT"
reset_env
rm -f "$SIDIR/.server_version"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" '未找到 SI 版本信息' \
  && ok "缺 SI 版本信息时 apply 拒绝并提示" || bad "缺版本信息处理不对：$OUT"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && [ "$(kv MULTIAPP_SI_VERSION)" = '?' ] \
  && ok "缺版本信息时 check unsupported 且 SI_VERSION=?" || bad "缺版本信息 check 不对：$OUT"

# ---------- 8) 未知 sha：apply 拒绝、restore 失败 ----------
reset_env
set_unknown
run_capture check
[ "$(kv MULTIAPP_STATE)" = partial ] && ok "未知 sha（无 marker）→ partial" \
  || bad "未知 sha 状态不是 partial：$OUT"
run_capture apply
[ "$RC" = 1 ] && ok "未知 sha apply 退出码 1" || bad "未知 sha apply 退出码 $RC"
has "$(kv MULTIAPP_MSG)" 'SI 服务端文件不是已知版本' && ok "未知 sha apply 提示“不是已知版本”" \
  || bad "未知 sha apply MSG 不对：$OUT"
[ "$(server_sha)" = "$(sha_of "$T/seed")" ] && ok "未知 sha apply 不改文件" || bad "未知 sha apply 改了文件"
[ ! -f "$DATA/multiapp.state" ] && [ ! -d "$DATA/multiapp-backup" ] \
  && ok "未知 sha apply 不写 marker/不建备份" || bad "未知 sha apply 有副作用"
run_capture restore
[ "$RC" = 1 ] && ok "未知 sha 且无备份时 restore 退出码 1" || bad "未知 sha restore 退出码 $RC"
has "$(kv MULTIAPP_MSG)" '还原失败' && ok "restore 失败提示“还原失败：文件不是已知版本且缺少可用备份”" \
  || bad "restore 失败 MSG 不对：$OUT"
# 8b server 原版、daemon 未知：apply 拒绝在 daemon 检查
reset_env
cp -f "$T/seed" "$SIBIN/daemon-v$V"
run_capture apply
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" 'SI 守护文件不是已知版本' \
  && ok "daemon 未知 sha 时 apply 提示守护文件不是已知版本" || bad "daemon 未知 sha 处理不对：$OUT"
# 8c restore 无 SI 版本 / 无 daemon 文件
reset_env
rm -f "$SIDIR/.server_version"
run_capture restore
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" '找不到 SI 版本信息' \
  && ok "restore 缺 SI 版本信息时失败并提示" || bad "restore 缺版本信息处理不对：$OUT"
reset_env
rm -f "$SIBIN/daemon-v$V"
run_capture restore
[ "$RC" = 1 ] && has "$(kv MULTIAPP_MSG)" '找不到 SI 守护文件' \
  && ok "restore 缺 daemon 文件时失败并提示" || bad "restore 缺 daemon 文件处理不对：$OUT"

# ---------- 9) restore --force：文件未知但有备份 ----------
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 成功建立备份" || bad "prepare apply 失败：$OUT / $ERR"
set_unknown
run_capture check
[ "$(kv MULTIAPP_STATE)" = partial ] && ok "prepare：文件被破坏后 partial" \
  || bad "prepare 破坏后不是 partial：$OUT"
run_capture restore --force
[ "$RC" = 0 ] && ok "restore --force 有备份时退出码 0" || bad "restore --force 退出码 $RC：$OUT / $ERR"
[ "$(kv MULTIAPP_RESULT)" = ok ] && ok "restore --force RESULT=ok" || bad "restore --force RESULT 不对：$OUT"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "restore --force 从备份整份恢复两文件" || bad "restore --force 未恢复"
[ ! -f "$DATA/multiapp.state" ] && ok "restore --force 删除 marker" || bad "restore --force 后 marker 仍在"

# ---------- 10) ensure --boot 四态 ----------
# 10a marker+原版 → 重新打补丁
reset_env
write_marker_file
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure --boot（marker+原版）退出码 0" || bad "ensure 10a 退出码 $RC"
[ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] \
  && ok "ensure --boot 把被覆盖的原版重新打上补丁" || bad "ensure 10a 未重打补丁"
run_capture check
[ "$(kv MULTIAPP_STATE)" = on ] && ok "ensure 10a 后 STATE=on" || bad "ensure 10a 后不是 on：$OUT"
# 10b marker+已补丁+current → 不动
reset_env
set_patched
write_marker_file
_bs=$(backup_count)
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure --boot（marker+已补丁）退出码 0" || bad "ensure 10b 退出码 $RC"
[ "$(server_sha)" = "$SERVER_PATCH_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_PATCH_SHA" ] \
  && ok "ensure 10b 不动已补丁文件" || bad "ensure 10b 改动了已补丁文件"
[ "$(backup_count)" = "$_bs" ] && [ ! -d "$DATA/multiapp-backup" ] \
  && ok "ensure 10b 没触发 apply（不建备份）" || bad "ensure 10b 触发了 apply"
# 10c 无 marker+补丁残留 → 还原
reset_env
set_patched
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure --boot（无 marker+残留）退出码 0" || bad "ensure 10c 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 10c 无 marker 残留自动还原" || bad "ensure 10c 未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 10c 不写 marker" || bad "ensure 10c 写了 marker"
# 10d marker 但门禁失效 → 自动关闭
reset_env
set_patched
write_marker_file
USERS='0 10'
run_capture ensure --boot
[ "$RC" = 0 ] && ok "ensure --boot（门禁失效）退出码 0" || bad "ensure 10d 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "ensure 10d 门禁失效时自动关闭（还原文件）" || bad "ensure 10d 未自动关闭"
[ ! -f "$DATA/multiapp.state" ] && ok "ensure 10d 清除 marker" || bad "ensure 10d marker 仍在"
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "ensure 10d 后 check unsupported" \
  || bad "ensure 10d 后不是 unsupported：$OUT"

# ---------- 11) restore 不依赖门禁 ----------
reset_env
run_capture apply
[ "$RC" = 0 ] && ok "prepare：apply 开启" || bad "prepare apply 失败：$OUT / $ERR"
SDK=34; USERS='0 10'
run_capture check
[ "$(kv MULTIAPP_STATE)" = unsupported ] && ok "门禁变化后 check unsupported" \
  || bad "门禁变化后不是 unsupported：$OUT"
run_capture restore
[ "$RC" = 0 ] && ok "门禁失效后 restore 仍退出 0（不依赖门禁）" || bad "门禁失效后 restore 失败：$OUT / $ERR"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && [ "$(daemon_sha)" = "$DAEMON_ORIG_SHA" ] \
  && ok "门禁失效后 restore 仍能还原文件" || bad "门禁失效后 restore 未还原"
[ ! -f "$DATA/multiapp.state" ] && ok "门禁失效后 restore 仍清除 marker" || bad "门禁失效后 marker 仍在"
run_capture check
[ "$(kv MULTIAPP_DAEMON)" = original ] && ok "门禁失效时 check 仍显示 DAEMON=original" \
  || bad "门禁失效时 DAEMON 不对：$OUT"

# ---------- 12) busy / 退出码 / status ----------
reset_env
mkdir -p "$DATA/.si-multiapp.lock"
printf '%s\n' "$$" > "$DATA/.si-multiapp.lock/pid"
run_capture apply
[ "$RC" = 2 ] && ok "锁被占时 apply 退出码 2" || bad "锁被占 apply 退出码 $RC（应 2）"
[ "$(kv MULTIAPP_RESULT)" = busy ] && ok "锁被占 apply RESULT=busy" || bad "锁被占 RESULT 不对：$OUT"
run_capture restore
[ "$RC" = 2 ] && ok "锁被占时 restore 退出码 2" || bad "锁被占 restore 退出码 $RC（应 2）"
[ "$(kv MULTIAPP_RESULT)" = busy ] && ok "锁被占 restore RESULT=busy" || bad "锁被占 restore RESULT 不对：$OUT"
write_marker_file
run_capture ensure --boot
[ "$RC" = 0 ] && ok "锁被占时 ensure 仍退出 0（不阻断开机）" || bad "锁被占 ensure 退出码 $RC"
[ "$(server_sha)" = "$SERVER_ORIG_SHA" ] && ok "锁被占时 ensure 不改文件" || bad "锁被占 ensure 改了文件"
rm -rf "$DATA/.si-multiapp.lock"
run_capture apply
[ "$RC" = 0 ] && ok "释放锁后 apply 退出码 0" || bad "释放锁后 apply 失败：$OUT / $ERR"
run_capture status
[ "$RC" = 0 ] && ok "status 退出码 0" || bad "status 退出码 $RC"
has "$OUT" '多开支持：on' && ok "status 一行输出含“多开支持：on”" || bad "status 输出不对：$OUT"
run_capture bogus
[ "$RC" = 2 ] && ok "未知子命令退出码 2" || bad "未知子命令退出码 $RC"
has_err '用法' && ok "未知子命令 stderr 打用法" || bad "未知子命令没有用法提示：$ERR"

echo
[ "$fail" = 0 ] && { echo "multiapp.test: PASS"; exit 0; }
echo "multiapp.test: FAIL"; exit 1

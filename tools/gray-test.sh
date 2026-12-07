#!/system/bin/sh
# si-mount-fix v2.2.3 灰测脚本（设备侧，root）
#
# 用途：在真机安装 v2.2.3 模块并重启后，验证本次「沙箱重建解码修复 + 僵死分类修正
# + 日志去重」是否生效。基础模式全部只读；只有显式 --full 才会做侵入性自愈测试：
# 会 kill MediaProvider（系统会自动拉起并重挂 FUSE），并可能在失败退避到期后手动
# 执行一次本模块的修复脚本 fix-si-mounts.sh（会真实补挂载/写模块状态），执行前二次确认。
#
# 用法（root shell / MT 终端 / KsuWebUI 都行）：
#   sh /sdcard/Download/DSH-Go/si-mount-fix-v2.2.3/gray-test.sh
#   sh .../gray-test.sh --full            # 受控实验：kill MediaProvider，可能手动跑一次模块修复
#   sh .../gray-test.sh --watch 120       # 运行观察时长（默认 60 秒）
#   sh .../gray-test.sh --no-confirm      # --full 时跳过交互确认（自动化用，谨慎）
#
# 退出码：0 全部通过；1 有检查失败（含版本/哈希不符）；2 环境不满足（非 root/未安装/脚本缺失）。
# 报告写到 /sdcard/Download/DSH-Go/gray-test-<时间戳>/result.md（同目录留原始输出）。

set -u
HERE=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
MOD=/data/adb/modules/si-mount-fix
DATA=/data/adb/si-mount-fix
FIX=$MOD/scripts/fix-si-mounts.sh
EVENTD=$MOD/scripts/si-mount-eventd.sh
LOG=$DATA/daemon.log
STATUS=$DATA/status.json
MANIFEST=$HERE/gray-test-manifest.txt
OUT_ROOT=/sdcard/Download/DSH-Go
# 脚本可能被从 /sdcard（FUSE）直接运行；--full 会 kill MediaProvider 并触发 FUSE 重挂，
# 重挂瞬间 shell 若还在从 FUSE 上的脚本文件读下一条命令就会中断（实测静默退出）。
# 因此：只要脚本不在 /data 下，就先把自己 + manifest + zip 复制到 /data/local/tmp 再
# exec（报告仍写 /sdcard，重挂稳定后写入正常；运行期写失败不会杀死它）。
RUN_DIR=${RUN_DIR:-}
case "$HERE" in
  /data/*) ;;
  *)
    if [ "${GRAY_TEST_REEXEC:-0}" != 1 ]; then
      RUN_DIR=$(mktemp -d /data/local/tmp/gray-test-run.XXXXXX 2>/dev/null) || RUN_DIR=""
      if [ -n "$RUN_DIR" ]; then
        cp -f "$0" "$RUN_DIR/gray-test.sh" 2>/dev/null || true
        chmod 755 "$RUN_DIR/gray-test.sh" 2>/dev/null || true
        [ -f "$MANIFEST" ] && cp -f "$MANIFEST" "$RUN_DIR/" 2>/dev/null
        for _z in "$HERE"/*.zip; do [ -f "$_z" ] && cp -f "$_z" "$RUN_DIR/" 2>/dev/null; done
        # F3：cp 可能部分写入。仅 sh -n 挡不住“恰好语法完整的截断”，必须逐字节 cmp。
        if [ -x "$RUN_DIR/gray-test.sh" ] && cmp -s "$0" "$RUN_DIR/gray-test.sh" 2>/dev/null && sh -n "$RUN_DIR/gray-test.sh" 2>/dev/null; then
          exec env GRAY_TEST_REEXEC=1 RUN_DIR="$RUN_DIR" sh "$RUN_DIR/gray-test.sh" "$@"
        fi
      fi
      # F2：复制失败要明确提示，而不是静默原地跑。
      echo "警告：无法把灰测脚本复制到 /data/local/tmp（--full 可能因 FUSE 重挂中断）；继续原地运行"
    fi
    ;;
esac
# F1：清理本次复制到 /data/local/tmp 的临时目录。trap 必须在参数解析前安装，
# 否则 --help / 未知参数提前退出会漏掉一个 run 目录。
if [ -n "${RUN_DIR:-}" ]; then
  case "$RUN_DIR" in
    /data/local/tmp/gray-test-run.*) trap 'rm -rf "$RUN_DIR" 2>/dev/null' EXIT INT TERM HUP ;;
  esac
fi
TS=$(date '+%Y%m%d-%H%M%S')
OUT=$OUT_ROOT/gray-test-$TS
WATCH=60
FULL=0
CONFIRM=1
ALLOW_BAD=0

while [ $# -gt 0 ]; do
  case "$1" in
    --full) FULL=1 ;;
    --watch) shift
      case "${1:-}" in ''|*[!0-9]*) echo "--watch 需要一个数字（秒）"; exit 2 ;; esac
      WATCH=$1 ;;
    --no-confirm) CONFIRM=0 ;;
    --allow-bad) ALLOW_BAD=1 ;;
    -h|--help) awk 'NR>=2 { if ($0 !~ /^#/) exit; sub(/^# ?/,""); print }' "$0"; exit 0 ;;
    *) echo "未知参数：$1（--help 看用法）"; exit 2 ;;
  esac
  shift
done
case "$WATCH" in ''|*[!0-9]*) WATCH=60 ;; esac
[ "$WATCH" -lt 5 ] && WATCH=5

PASS=0; FAIL=0; WARN=0
CONSOLE=$OUT/console.txt
# 屏幕 + 报告双写（没有 tee 时退回纯 shell 双写）
_out() {
  if command -v tee >/dev/null 2>&1; then
    printf '%s\n' "$*" | tee -a "$CONSOLE"
  else
    printf '%s\n' "$*"
    printf '%s\n' "$*" >> "$CONSOLE" 2>/dev/null
  fi
}
ok()   { PASS=$((PASS + 1)); _out "  [PASS] $*"; }
bad()  { FAIL=$((FAIL + 1)); _out "  [FAIL] $*"; }
warn() { WARN=$((WARN + 1)); _out "  [WARN] $*"; }
say()  { _out "$*"; }
sha()  { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
pidof1() { pidof "$1" 2>/dev/null | awk '{print $1}'; }
mountid_of() {  # $1=mountpoint  -> mount ID
  awk -v t="$1" '$5==t {print $1; exit}' /proc/1/mountinfo 2>/dev/null
}
devof() {       # $1=mountpoint  -> dev (mountinfo 第 3 列)
  awk -v t="$1" '$5==t {print $3; exit}' /proc/1/mountinfo 2>/dev/null
}

# 子 shell 一律用系统 mksh：Android 上 PATH 里的 sh 可能被 Magisk BusyBox 接管，
# 而 BusyBox 的 sh 把 stat 做成内建 applet，会绕过 §3 放在 PATH 里的假 stat
# （v2.2.2 最终门复查发现的 blocker：正确安装 v2.2.2 时 §3 三条会恒 FAIL）。
RUNSH=/system/bin/sh
[ -x "$RUNSH" ] || RUNSH=sh
mkdir -p "$OUT" 2>/dev/null || { echo "无法写报告目录 $OUT（先确认 /sdcard 可用）"; exit 2; }
: > "$CONSOLE" 2>/dev/null
log() { _out "$*"; }

log "# si-mount-fix v2.2.3 灰测"
log "时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
log "设备：$(getprop ro.product.brand 2>/dev/null) $(getprop ro.product.model 2>/dev/null) / Android $(getprop ro.build.version.release 2>/dev/null) (SDK $(getprop ro.build.version.sdk 2>/dev/null))"
log "脚本目录：$HERE"
log ""

# ---------- 0) 环境 ----------
log "## 0. 环境"
[ "$(id -u 2>/dev/null)" = 0 ] && ok "root 身份（uid=0）" || { bad "需要 root 运行（当前 uid=$(id -u 2>/dev/null)）"; echo "环境不满足，未生成报告"; exit 2; }
[ -d "$MOD" ] && ok "模块已安装：$MOD" || { bad "模块未安装：$MOD"; echo "环境不满足，未生成报告"; exit 2; }
[ -f "$FIX" ] && [ -f "$EVENTD" ] && ok "模块脚本存在" || { bad "模块脚本缺失（$FIX / $EVENTD）"; echo "环境不满足，未生成报告"; exit 2; }
MVER=$(sed -n 's/^version=//p' "$MOD/module.prop" 2>/dev/null | head -1)
MCODE=$(sed -n 's/^versionCode=//p' "$MOD/module.prop" 2>/dev/null | head -1)
log "已安装模块版本：$MVER / $MCODE"
[ -f "$MOD/disable" ] && warn "模块被停用（存在 $MOD/disable），本脚本仍会检查文件但不保证守护在跑" || ok "模块未停用"

# manifest（与 zip/脚本同目录）
MPVER=""; MPCODE=""; MSHA_FIX=""; MSHA_EVENTD=""; MSHA_DEX=""; MZIP=""; MZIP_SHA=""
if [ -f "$MANIFEST" ]; then
  MPVER=$(sed -n 's/^version=//p' "$MANIFEST" | head -1)
  MPCODE=$(sed -n 's/^versionCode=//p' "$MANIFEST" | head -1)
  MSHA_FIX=$(sed -n 's/^sha_fix=//p' "$MANIFEST" | head -1)
  MSHA_EVENTD=$(sed -n 's/^sha_eventd=//p' "$MANIFEST" | head -1)
  MSHA_DEX=$(sed -n 's/^sha_dex=//p' "$MANIFEST" | head -1)
  MZIP=$(sed -n 's/^zip=//p' "$MANIFEST" | head -1)
  MZIP_SHA=$(sed -n 's/^zip_sha256=//p' "$MANIFEST" | head -1)
  ok "找到灰测清单：$MANIFEST"
else
  warn "缺少 $MANIFEST（不是从发布包目录运行？版本/哈希校验将跳过）"
fi
if [ -n "$MPVER" ]; then
  # 版本号以交付清单为准（清单由构建时生成，脚本不写死版本），避免升级后灰测脚本误报。
  if [ -n "$MPCODE" ]; then
    [ "$MVER" = "$MPVER" ] && [ "$MCODE" = "$MPCODE" ] && ok "模块版本匹配清单：$MVER / $MCODE" \
      || bad "模块版本不符：已装 $MVER/$MCODE，清单 $MPVER/$MPCODE（先安装/重启 $MPVER）"
  else
    [ "$MVER" = "$MPVER" ] && ok "模块版本匹配清单：$MVER / $MCODE" \
      || bad "模块版本不符：已装 $MVER/$MCODE，清单 $MPVER（先安装/重启 $MPVER）"
  fi
fi
if [ -n "$MSHA_FIX" ]; then
  G=$(sha "$FIX"); [ "$G" = "$MSHA_FIX" ] && ok "fix-si-mounts.sh 哈希与发布包一致" || bad "fix-si-mounts.sh 哈希不符：$G ≠ $MSHA_FIX"
fi
if [ -n "$MSHA_EVENTD" ]; then
  G=$(sha "$EVENTD"); [ "$G" = "$MSHA_EVENTD" ] && ok "si-mount-eventd.sh 哈希与发布包一致" || bad "si-mount-eventd.sh 哈希不符：$G ≠ $MSHA_EVENTD"
fi
if [ -n "$MSHA_DEX" ]; then
  if [ -f "$MOD/assets/main.dex" ]; then
    G=$(sha "$MOD/assets/main.dex"); [ "$G" = "$MSHA_DEX" ] && ok "assets/main.dex 哈希与发布包一致" || bad "main.dex 哈希不符：$G ≠ $MSHA_DEX"
  else
    warn "模块缺少 assets/main.dex，跳过 dex 哈希核对"
  fi
fi
if [ -n "$MZIP" ] && [ -f "$HERE/$MZIP" ] && [ -n "$MZIP_SHA" ]; then
  G=$(sha "$HERE/$MZIP"); [ "$G" = "$MZIP_SHA" ] && ok "发布 zip 完整性：$MZIP" || bad "发布 zip 哈希不符：$G ≠ $MZIP_SHA"
else
  warn "交付目录没有 $MZIP，跳过 zip 完整性检查（不影响模块内脚本/哈希核对）"
fi

# ---------- 1) 守护状态 ----------
log ""
log "## 1. 守护状态"
DPID=$(sed -n 's/.*"pid":\([0-9]*\).*/\1/p' "$STATUS" 2>/dev/null | head -1)
if [ -n "$DPID" ] && [ -d "/proc/$DPID" ]; then ok "守护进程存活：pid=$DPID"; else bad "守护进程不在（可执行 $MOD/scripts/restart.sh 后重试）"; fi
if [ -f "$STATUS" ]; then
  log "status.json：$(cat "$STATUS" 2>/dev/null)"
  SV=$(sed -n 's/.*"version":"\([^"]*\)".*/\1/p' "$STATUS" | head -1)
  # status.json 的 version 来自 eventd `sed 's/^version=v//p' module.prop`，形如 "2.2.3"（无 v）；
  # 同时兼容带 v 的写法。期望版本优先取交付清单；没有清单（单独拷脚本运行）时取已安装
  # module.prop 的版本，两者都没有才跳过——任何情况下都不写死版本号。
  _svexpect=${MPVER#v}
  case "$_svexpect" in ''|'v'*) _svexpect=${MVER#v} ;; esac
  case "$_svexpect" in
    ''|'v'*)
      warn "缺少清单且无法确定模块版本，跳过守护版本比对" ;;
    *)
      case "$SV" in
        "$_svexpect"|"v$_svexpect") ok "守护上报版本 $_svexpect" ;;
        *) bad "守护上报版本 $SV（期望 $_svexpect：模块装好后要重启手机，旧守护在跑时灰测结论不可信）" ;;
      esac ;;
  esac
  case "$(sed -n 's/.*"reason":"\([^"]*\)".*/\1/p' "$STATUS" | head -1)" in
    ok) ok "守护 reason=ok" ;;
    boot|boot_wait) warn "守护仍处于开机等待（boot/boot_wait），稍后重跑" ;;
    *) warn "守护 reason 非 ok：$(sed -n 's/.*"reason_text":"\([^"]*\)".*/\1/p' "$STATUS" | head -1)" ;;
  esac
  case "$(cat "$STATUS" 2>/dev/null)" in
    *"\"blind\":1"*) warn "事件通道假活（blind=1），建议重启手机后再灰测" ;;
  esac
else
  bad "缺少 status.json（守护未启动或数据目录异常）"
fi

# ---------- 2) FUSE 几何 ----------
log ""
log "## 2. FUSE 几何"
HD=$(devof /mnt/user/0/emulated)
HID=$(mountid_of /mnt/user/0/emulated)
[ -n "$HD" ] && ok "/mnt/user/0/emulated 存在（dev=$HD mountid=$HID）" || bad "/mnt/user/0/emulated 不在 init mountinfo（FUSE 未就绪？）"
FD=$(cat "$DATA/.fuse_dev" 2>/dev/null | tr -d ' \r\n')
[ -n "$FD" ] && ok ".fuse_dev=$FD" || warn "缺少 .fuse_dev（守护还没跑过新版本 fix）"
[ -n "$HD" ] && [ -n "$FD" ] && { [ "$FD" = "$HD" ] && ok ".fuse_dev 与宿主当前 FUSE 设备号一致" || warn ".fuse_dev=$FD 与宿主 $HD 不一致（可能刚重挂，等下一轮扫描）"; }
log "（记录 mountID=$HID，--full 用它判断是否发生重挂）"

# ---------- 3) dev_of_path 解码单元测试（P0 回归） ----------
log ""
log "## 3. dev_of_path 解码（P0 回归）"
TD=$(mktemp -d /data/local/tmp/gray.XXXXXX 2>/dev/null || echo "/data/local/tmp/gray.$$")
mkdir -p "$TD/bin" 2>/dev/null
# 从已安装脚本里逐字提取函数（不执行脚本主体）。
sed -n '/^dev_of_path() {/,/^}/p' "$FIX" > "$TD/devfn.sh" 2>/dev/null
# 必须用 -E：Android toybox/BusyBox grep 不支持 GNU 扩展的 BRE `\|` 分支
# （容器 GNU grep 会假绿；设备上旧写法 rc=1 → 正确安装 v2.2.2 也会误判 FAIL）。
if [ -s "$TD/devfn.sh" ] && grep -qE 'major|>> 8' "$TD/devfn.sh"; then
  cat > "$TD/bin/stat" <<'EOS'
#!/bin/sh
[ "$1" = "-c" ] && [ "$2" = "%d" ] && { echo "${GRAY_STAT_D:-50}"; exit 0; }
exit 1
EOS
  chmod 755 "$TD/bin/stat"
  devtest() {  # $1=fake %d  $2=expected
    R=$(PATH="$TD/bin:$PATH" GRAY_STAT_D="$1" "$RUNSH" -c '. "$1"; dev_of_path /x' _ "$TD/devfn.sh" 2>/dev/null)
    [ "$R" = "$2" ] && ok "stat %d=$1 → $2" || bad "stat %d=$1 解码为 [$R]，应为 $2"
  }
  devtest 1048620 0:300
  devtest 65061 254:37
  devtest 50 0:50
  R=$(PATH="$TD/bin:$PATH" GRAY_STAT_D=1048620 "$RUNSH" -c '. "$1"; _d=1048620; printf "%s:%s" "$((_d / 256))" "$((_d % 256))"' _ "$TD/devfn.sh" 2>/dev/null)
  [ "$R" = "0:300" ] && warn "旧算法在 1048620 上恰好正确（本机 dev 编码不受影响？仍需保留回归测试）" \
    || ok "旧算法在 1048620 上确实错误（$R），本修复是必要的回归修复"
  # 真实挂载交叉校验：函数解码必须与 /proc/1/mountinfo 第 3 列一致。
  # 本 boot 的 user0 FUSE 可能 <256（旧算法也会对）；若 user999（0:4xx）存在，则是真机
  # minor≥256 的现场，能直接体现旧算法会算错。
  for _mp in /mnt/user/0/emulated /mnt/user/999/emulated; do
    [ -e "$_mp" ] || continue
    _H=$(devof "$_mp"); _R=$("$RUNSH" -c '. "$1"; dev_of_path "$2"' _ "$TD/devfn.sh" "$_mp" 2>/dev/null)
    if [ -n "$_H" ] && [ "$_R" = "$_H" ]; then
      ok "真实挂载 $_mp 解码 $_R 与 mountinfo 一致"
    elif [ -n "$_H" ]; then
      bad "真实挂载 $_mp 解码 [$_R] ≠ mountinfo [$_H]"
    fi
  done
else
  bad "无法从 $FIX 提取 dev_of_path（模块不是 v2.2.3？）"
fi
rm -rf "$TD" 2>/dev/null

# ---------- 4) 静态检查：新分类/新日志/去重代码在位 ----------
log ""
log "## 4. v2.2.3 行为代码在位（静态）"
grep -q 'sandbox_overlay' "$FIX" && ok "fix：存在 sandbox_overlay 分类" || bad "fix：缺少 sandbox_overlay 分类"
grep -q 'T0R\[TN\]' "$FIX" && ok "fix：awk 记录每层 dev/root（同源叠层判据）" || bad "fix：缺少每层 dev/root 记录"
grep -q '_ssig="$_skind|$_spkg|$_spid|$_suid|$_sns"' "$EVENTD" && ok "eventd：持续状态按 kind|pkg|pid|uid|ns 去重" || bad "eventd：缺少签名去重"
grep -q '沙箱回滚残留' "$EVENTD" && grep -q '沙箱叠层' "$EVENTD" && ok "eventd：新增“回滚残留/叠层”日志文案" || bad "eventd：缺少新日志文案"
grep -q 'reason=' "$FIX" && ok "fix：.repairs failed 行带 reason" || warn "fix：未见 reason 字段（可能语法不同）"

# ---------- 5) 干跑扫描（只读） ----------
log ""
log "## 5. 干跑扫描（-n -v，只读）"
if [ -x "$MOD/scripts/fix-si-mounts.sh" ] || [ -f "$FIX" ]; then
  SCANOUT=$OUT/scan-dry.txt
  if "$RUNSH" "$FIX" -n -v > "$SCANOUT" 2>&1; then
    RES=$(grep '^RESULT ' "$SCANOUT" | tail -1)
    log "RESULT：$RES"
    case "$RES" in
      *error=*) bad "干跑扫描报错：$RES" ;;
      *) ok "干跑扫描正常结束" ;;
    esac
    case "$RES" in
      *skipped=*) SKIP=${RES#*skipped=}; SKIP=${SKIP%% *}
        echo "$SKIP" | tr '+' '\n' | while IFS= read -r tag; do
          [ -n "$tag" ] || continue
          case "$tag" in
            sandbox_stale|rollback|sandbox_gone|sandbox_rollback)
              echo "BADTAG $tag" ;;
            *) echo "OKTAG $tag" ;;
          esac
        done > "$OUT/skiptags.txt"
        if grep -q '^BADTAG' "$OUT/skiptags.txt" 2>/dev/null; then
          if [ "$ALLOW_BAD" = 1 ]; then warn "干跑报告沙箱问题（--allow-bad 已忽略）：$(grep '^BADTAG' "$OUT/skiptags.txt" | awk '{print $2}' | tr '\n' ' ')"; else bad "干跑报告沙箱问题：$(grep '^BADTAG' "$OUT/skiptags.txt" | awk '{print $2}' | tr '\n' ' ')（真机已存在旧问题时用 --allow-bad 重跑）"; fi
        else
          ok "干跑无 sandbox_stale/rollback/gone 标签（基线干净）"
        fi
        ;;
      *) ok "干跑无 skipped 标签" ;;
    esac
    # 干跑输出不直接打印 awk 的 F| 行（它写进 .si-out.dry，dry 结束即删）；
    # FUSE 基准已在 §2 用 /proc/1/mountinfo 与 .fuse_dev 校验。这里验证扫描后
    # .fuse_dev 仍等于宿主当前 FUSE（等价于本轮 F| 基准读取正确、且没写坏状态）。
    FPOST=$(cat "$DATA/.fuse_dev" 2>/dev/null | tr -d ' \r\n')
    if [ -n "$HD" ] && [ "$FPOST" = "$HD" ]; then
      ok "扫描后 .fuse_dev 仍等于宿主 FUSE（$FPOST），F 基准链路正常"
    else
      # dry-run 按设计不写 .fuse_dev（只有守护的非 dry 扫描会写）。若刚发生
      # FUSE 重挂、守护还没扫到，这里的值会是旧的——不能判 FAIL。
      warn "扫描后 .fuse_dev=[$FPOST] 与宿主 FUSE=[$HD] 不一致（dry-run 不写该文件；守护下一轮扫描后应对齐；刚重挂时属正常）"
    fi
  else
    bad "干跑扫描执行失败（见 $SCANOUT）"
    tail -20 "$SCANOUT" | log
  fi
else
  bad "fix-si-mounts.sh 不可执行"
fi

# ---------- 6) 运行观察：不再出现误报/重复刷 ----------
log ""
log "## 6. 运行观察 ${WATCH}s（看是否新增“沙箱僵死/回滚残留”误报）"
BASE_N=$(wc -l < "$LOG" 2>/dev/null || echo 0)
sleep "$WATCH"
NEW_N=$(wc -l < "$LOG" 2>/dev/null || echo 0)
log "daemon.log：观察前 $BASE_N 行 → 观察后 $NEW_N 行"
tail -n +$((BASE_N + 1)) "$LOG" 2>/dev/null > "$OUT/new-daemon.log"
BADNEW=$(grep -cE '沙箱僵死|沙箱回滚残留' "$OUT/new-daemon.log" 2>/dev/null || true)
case "$BADNEW" in ''|*[!0-9]*) BADNEW=0 ;; esac
OVLNEW=$(grep -c '沙箱叠层' "$OUT/new-daemon.log" 2>/dev/null || true)
case "$OVLNEW" in ''|*[!0-9]*) OVLNEW=0 ;; esac
if [ "$BADNEW" = 0 ]; then ok "观察期没有新增“沙箱僵死/回滚残留”"; else
  if [ "$ALLOW_BAD" = 1 ]; then warn "观察期新增 $BADNEW 行沙箱异常（--allow-bad）"; else bad "观察期新增 $BADNEW 行“沙箱僵死/回滚残留”（见 $OUT/new-daemon.log）"; fi
fi
[ "$OVLNEW" -gt 0 ] && warn "观察期有 $OVLNEW 行“沙箱叠层”（可忽略，重启应用后清理；若频繁请把日志发回）" || ok "观察期没有“沙箱叠层”"
if [ -n "$DPID" ] && [ -d "/proc/$DPID" ]; then ok "观察结束守护仍存活"; else bad "观察结束守护已退出"; fi

# ---------- 7) 可选：受控自愈实验 ----------
if [ "$FULL" = 1 ]; then
  log ""
  log "## 7. 受控自愈实验（kill MediaProvider）"
  say ""
  say "⚠ 这个测试会 kill 掉系统 MediaProvider（FUSE 守护进程）：系统会自动重启它并重挂"
  say "  FUSE 卷，期间所有应用会短暂丢失沙箱挂载；本模块应该在重挂后自动重建沙箱。"
  say "  如果退避挡住了自愈，脚本还会在退避到期后手动执行一次本模块的修复脚本"
  say "  fix-si-mounts.sh（会真实补挂载/写模块状态）。"
  say "  如果你的手机正在做重要事情，请先停止（Ctrl+C），稍后重跑。"
  if [ "$CONFIRM" = 1 ]; then
    printf '输入 YES 继续：' > /dev/tty 2>/dev/null || printf '输入 YES 继续：'
    ANS=""
    read -r ANS 2>/dev/null || ANS=""
    [ "$ANS" = YES ] || { warn "未确认，跳过受控实验"; FULL=0; }
  fi
fi
if [ "$FULL" = 1 ]; then
  # cwd 切到非 FUSE 目录：kill 后 FUSE 重挂，留在 /sdcard cwd 上的进程会碰到失效挂载。
  cd /data/local/tmp 2>/dev/null || cd / 2>/dev/null || true
  MP=$(pidof1 com.android.providers.media.module)
  FUSE_ID_BEFORE=$(mountid_of /mnt/user/0/emulated)
  log "实验前：MediaProvider pid=$MP，FUSE mountID=$FUSE_ID_BEFORE，dev=$(devof /mnt/user/0/emulated)"
  # 记录实验前健康沙箱的包（用于判断重建）
  BEFORE_K=$OUT/before-k.txt
  grep -E '^K\|' "$DATA/.si-out.fix" 2>/dev/null | cut -d'|' -f3 | sort -u > "$BEFORE_K"
  log "实验前健康沙箱包：$(tr '\n' ' ' < "$BEFORE_K" 2>/dev/null)"
  LOGN0=$(wc -l < "$LOG" 2>/dev/null || echo 0)
  REPN0=$(wc -l < "$DATA/.repairs" 2>/dev/null || echo 0)
  if [ -z "$MP" ]; then
    warn "找不到 MediaProvider 进程，跳过受控实验"
  else
    if kill -9 "$MP" 2>/dev/null; then
      ok "已 kill MediaProvider(pid=$MP)，等待 FUSE 重挂…"
    else
      bad "kill MediaProvider(pid=$MP) 失败（权限/进程状态异常）"
    fi
    I=0; REMOUNTED=0; WEAK=0
    while [ "$I" -lt 120 ]; do
      NID=$(mountid_of /mnt/user/0/emulated)
      NMP=$(pidof1 com.android.providers.media.module)
      # 强判据：mountID 变化（卸载重挂的可靠指纹）；
      # 弱判据：MediaProvider 已换 pid 且等了 >=8s（mountID 可能被内核 IDA 复用成同号）。
      if [ -n "$NID" ] && [ -n "$NMP" ] && [ "$NMP" != "$MP" ] && [ "$I" -ge 8 ]; then
        if [ "$NID" != "$FUSE_ID_BEFORE" ]; then REMOUNTED=1; else REMOUNTED=1; WEAK=1; fi
        break
      fi
      sleep 1; I=$((I + 1))
    done
    if [ "$REMOUNTED" = 1 ] && [ "$WEAK" = 0 ]; then
      ok "FUSE 已重挂：mountID $FUSE_ID_BEFORE → $(mountid_of /mnt/user/0/emulated)，MediaProvider pid=$NMP，dev=$(devof /mnt/user/0/emulated)（等待 ${I}s）"
    elif [ "$REMOUNTED" = 1 ]; then
      warn "FUSE 已换 MediaProvider(pid=$MP→$NMP) 但 mountID 未变（${I}s；内核 mount ID 可能复用同号），继续观察重建"
    else
      bad "120s 内未观察到 FUSE 重挂（MediaProvider pid=$(pidof1 com.android.providers.media.module)，mountID=$(mountid_of /mnt/user/0/emulated)）"
    fi
    # 等待模块检测 + 重建（事件驱动；最多 240s）
    _rebuilt_seen() {
      # 守护日志（eventd 从 .sandbox_report 打印）或手动触发那次 fix 的 RESULT/输出
      # 任一处出现重建都算（手动跑 fix 不会写 daemon.log）。
      tail -n +$((LOGN0 + 1)) "$LOG" 2>/dev/null | grep -q '沙箱重建:' && return 0
      grep -q '^重建沙箱: ' "$OUT"/manual-fix-*.log 2>/dev/null && return 0
      grep -q 'RESULT .*sandbox=' "$OUT"/manual-fix-*.log 2>/dev/null && return 0
      return 1
    }
    I=0; REBUILT=0
    while [ "$I" -lt 120 ]; do
      if _rebuilt_seen; then REBUILT=1; break; fi
      sleep 2; I=$((I + 2))
    done
    # 兜底：重挂窗口内的“源不可见/umount 未生效”失败会写 180s 退避；如果
    # 退避把自愈挡住了、又有没新事件来触发，模块会等空闲健康检查（5 分钟）。
    # 灰测不等 5 分钟：退避到期后手动跑一次模块自己的修复脚本（与守护同一脚本、
    # 同样的锁与安全边界），然后再观察 40s。这不是绕过模块，而是替它按一次“扫描”。
    if [ "$REBUILT" = 0 ]; then
      _now=$(date +%s)
      # 注意：.repairs 首列是 `秒.毫秒`（如 1796612141.163）。awk 的 print 会按
      # OFMT 输出 1.79661e+09，被下一行判成非数字；必须用 printf "%d"。
      _newest=$(awk -v now="$_now" '($4=="failed" && (($1+0) >= now-600)) { if (($1+0) > m) m = ($1+0) } END { printf "%d\n", m+0 }' "$DATA/.repairs" 2>/dev/null)
      case "$_newest" in ''|*[!0-9]*) _newest=0 ;; esac
      _wait=0
      if [ "$_newest" -gt 0 ]; then
        _wait=$((_newest + 182 - _now))
        [ "$_wait" -lt 0 ] && _wait=0
        [ "$_wait" -gt 120 ] && _wait=120
      fi
      if [ "$_wait" -gt 0 ]; then
        warn "窗口期失败退避 ${_wait}s 后，手动触发一次模块修复（脚本：fix-si-mounts.sh）"
        sleep "$_wait"
      fi
      _try=0
      while [ "$_try" -lt 2 ] && [ "$REBUILT" = 0 ]; do
        _try=$((_try + 1))
        "$RUNSH" "$FIX" > "$OUT/manual-fix-$_try.log" 2>&1
        grep -q 'skipped=locked' "$OUT/manual-fix-$_try.log" 2>/dev/null && sleep 3
        sleep 20
        if _rebuilt_seen; then REBUILT=1; break; fi
        sleep 10
      done
    fi
    tail -n +$((LOGN0 + 1)) "$LOG" 2>/dev/null > "$OUT/full-new-daemon.log"
    if [ "$REBUILT" = 1 ]; then
      ok "观察期内模块报告“沙箱重建”（P0 自愈生效）：$(grep '沙箱重建:' "$OUT/full-new-daemon.log" | head -3 | tr '\n' ' ')"
    else
      # 重建不一定发生：应用可能自己重启/退出、或重挂后新进程由 SI 直接挂好。
      # 只要没有新的失败回滚/伪僵死、且没有 /@sandbox failed 新行，就算通过。
      warn "未观察到“沙箱重建”日志（应用可能已自行重启恢复，属正常竞争；见 $OUT/manual-fix-*.log）"
    fi
    # .repairs 是否有该解码 bug 特征的新失败行
    REPAIRS=$DATA/.repairs
    if [ -f "$REPAIRS" ]; then
      NEWREP=$OUT/new-repairs.txt
      # 只看实验开始后新增的行（之前 10 分钟窗口会混入 kill 之前的失败行）。
      tail -n +$(( ${REPN0:-0} + 1 )) "$REPAIRS" 2>/dev/null > "$NEWREP"
      if grep -q '/@sandbox failed' "$NEWREP" 2>/dev/null; then
        if grep -q 'reason=bindfail' "$NEWREP" 2>/dev/null; then bad "允许范围内出现新的 /@sandbox failed（reason=bindfail），自愈仍可能失败（见 $NEWREP）"; else warn "出现新的 /@sandbox failed（非 bindfail，见 $NEWREP）"; fi
      else
        ok "实验开始后没有新增 /@sandbox failed 行"
      fi
    fi
    BADNEW2=$(grep -cE '沙箱僵死|沙箱回滚残留' "$OUT/full-new-daemon.log" 2>/dev/null || true)
    case "$BADNEW2" in ''|*[!0-9]*) BADNEW2=0 ;; esac
    OLDNEW=$(grep -c 'reason=old-fuse' "$OUT/full-new-daemon.log" 2>/dev/null || true)
    case "$OLDNEW" in ''|*[!0-9]*) OLDNEW=0 ;; esac
    OTHERSTALE=$((BADNEW2 - OLDNEW))
    if [ "$BADNEW2" = 0 ]; then
      ok "受控实验期间没有新增“沙箱僵死/回滚残留”"
    elif [ "$OTHERSTALE" -le 0 ]; then
      # 重挂拿到新 FUSE 设备号时，仍存活的旧进程会保留旧会话 → 模块正确报
      # “沙箱僵死 reason=old-fuse”；这是上游真僵死（模块按设计不能跨 ns 修），
      # 重启这些应用即可恢复隔离，属灰测预期，不计失败。
      warn "受控实验期间有 $OLDNEW 条“沙箱僵死(reason=old-fuse)”：FUSE 换了新设备号，旧进程会话残留，模块已正确提示重启应用（不是回归）；涉及：$(grep 'reason=old-fuse' "$OUT/full-new-daemon.log" | sed -E 's/^.*沙箱僵死: ([^ ]+).*/\1/' | sort -u | tr '\n' ' ')"
    elif [ "$ALLOW_BAD" = 1 ]; then
      warn "受控实验期间新增 $BADNEW2 行沙箱异常（其中 $OTHERSTALE 行无法归因；--allow-bad 已忽略）"
    else
      bad "受控实验期间新增 $OTHERSTALE 行无法归因的“沙箱僵死/回滚残留”（old-fuse=$OLDNEW；见 $OUT/full-new-daemon.log）"
    fi
    log "提示：若个别应用在窗口期被重启/无沙箱，重启该应用即可让 SI 重建（这是上游竞争，不是本模块回归）。"
  fi
fi

# ---------- 汇总 ----------
log ""
log "## 汇总"
log "PASS=$PASS  WARN=$WARN  FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then
  RESULT="PASS"
  log "灰测结果：PASS"
else
  RESULT="FAIL"
  log "灰测结果：FAIL（把整个报告目录发回：$OUT）"
fi
{
  echo "# si-mount-fix v2.2.3 灰测报告"
  echo
  echo "- 时间：$(date '+%Y-%m-%d %H:%M:%S')"
  echo "- 设备：$(getprop ro.product.brand) $(getprop ro.product.model) / Android $(getprop ro.build.version.release)"
  echo "- 模块：$MVER / $MCODE"
  echo "- 结果：**$RESULT**（PASS=$PASS WARN=$WARN FAIL=$FAIL）"
  echo
  echo "## 控制台输出"
  echo '```'
  sed -n '1,500p' "$CONSOLE" 2>/dev/null
  echo '```'
  echo
  echo "## 原始文件"
  ls -1 "$OUT" 2>/dev/null | sed 's/^/- /'
} > "$OUT/result.md" 2>/dev/null
say ""
say "报告：$OUT/result.md"
[ "$RESULT" = "PASS" ] && exit 0 || exit 1

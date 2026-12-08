#!/system/bin/sh
# clone-diag.sh — 多开/分身隔离诊断收集器（si-mount-fix）
#
# 在 Android 设备上以 root 运行，收集「多开/分身应用 + Storage Isolation（SI）
# + si-mount-fix 多开隔离」相关证据，打包到 /sdcard/Download/DSH-Go/clone-diag-<ts>/。
#
# 用法（手机 root 终端 / MT 管理器 root shell）：
#   su -c 'sh /sdcard/Download/DSH-Go/clone-diag/clone-diag.sh'
#   su -c 'sh /sdcard/Download/DSH-Go/clone-diag/clone-diag.sh --pkg com.tencent.mm'
#   su -c 'sh /sdcard/Download/DSH-Go/clone-diag/clone-diag.sh --no-start'
#
# 选项：
#   --pkg <包名>   指定要重点收集证据的分身应用（可多次）；不指定则自动列出
#                  克隆用户下的第三方应用，并默认带上 com.tencent.mm（如存在）。
#   --no-start     不自动启动探针 App（只收集静态证据与日志）。
#   -h, --help     显示帮助。
#
# 只读：不改系统设置、不改 SI 配置、不上传、不删除任何用户数据；
# 唯一动作是启动 DCIMGrid 探针 App 生成报告，然后打包诊断材料。
set -u
LC_ALL=C

TS=$(date +%Y%m%d-%H%M%S)
BASE_DIR=/sdcard/Download/DSH-Go
OUT=$BASE_DIR/clone-diag-$TS
PKGS=""
START_PROBE=1
PROBE_PKG=dev.si.dcimgrid

usage() {
  cat <<'EOF'
用法: sh clone-diag.sh [--pkg <包名>]... [--no-start]
  --pkg <包名>  重点收集的分身应用（可多次）
  --no-start    不自动启动探针 App
  -h, --help    显示本帮助
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --pkg)
      shift
      [ $# -gt 0 ] || { echo "--pkg 需要参数" >&2; exit 2; }
      PKGS="$PKGS $1"
      ;;
    --no-start) START_PROBE=0 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# ---------- 基本检查 ----------
if [ "$(id -u 2>/dev/null)" != "0" ]; then
  echo '需要 root 运行：su -c "sh <本脚本路径>"' >&2
  exit 1
fi
mkdir -p "$BASE_DIR" 2>/dev/null
rm -rf "$OUT" 2>/dev/null
mkdir -p "$OUT" 2>/dev/null || { echo "无法创建输出目录 $OUT" >&2; exit 1; }
LOG=$OUT/collect.log

say() {
  echo "$*" >> "$LOG" 2>/dev/null
  echo "$*"
}

# 系统繁忙时 pm/appops 会偶发 "Failed transaction"，重试几次再放弃。
run_retry() {
  _n=0
  while [ "$_n" -lt 5 ]; do
    if _out=$("$@" 2>&1); then
      printf '%s\n' "$_out"
      return 0
    fi
    _n=$((_n + 1))
    sleep 1
  done
  printf '%s\n' "${_out:-}"
  return 1
}

# toybox 兼容的时间戳；stat 在部分设备不可靠，用 find -newer 标记文件。
say "== clone-diag $TS start =="
say "device: $(getprop ro.product.brand 2>/dev/null) $(getprop ro.product.model 2>/dev/null) / Android $(getprop ro.build.version.release 2>/dev/null) / SDK $(getprop ro.build.version.sdk 2>/dev/null)"
say "fingerprint: $(getprop ro.build.fingerprint 2>/dev/null)"

# ---------- 00 设备信息 ----------
{
  echo "== 设备 / ROM =="
  for p in ro.product.brand ro.product.manufacturer ro.product.model ro.product.device \
           ro.build.version.release ro.build.version.sdk ro.build.version.security_patch \
           ro.build.fingerprint ro.build.type ro.build.tags ro.build.display.id; do
    echo "$p=$(getprop "$p" 2>/dev/null)"
  done
  echo
  echo "== uptime / date =="
  cat /proc/uptime 2>/dev/null
  date 2>/dev/null
} > "$OUT/00-device.txt" 2>&1

# ---------- 01 本模块状态 ----------
{
  echo "== module.prop =="
  cat /data/adb/modules/si-mount-fix/module.prop 2>/dev/null
  echo
  echo "== module 文件 =="
  ls -l /data/adb/modules/si-mount-fix/ 2>/dev/null
  echo
  echo "== si-multiapp.sh check =="
  sh /data/adb/modules/si-mount-fix/scripts/si-multiapp.sh check 2>&1
  echo
  echo "== status.json =="
  cat /data/adb/si-mount-fix/status.json 2>/dev/null
  echo
  echo "== daemon.log tail 120 =="
  tail -120 /data/adb/si-mount-fix/daemon.log 2>/dev/null
} > "$OUT/01-module.txt" 2>&1

# ---------- 02 SI 版本/文件 ----------
{
  echo "== SI server version =="
  cat /data/adb/storage-isolation/.server_version 2>/dev/null
  echo
  echo "== SI app =="
  dumpsys package moe.shizuku.redirectstorage 2>/dev/null | grep -E "versionName=|versionCode=|firstInstallTime|lastUpdateTime" | head -8
  echo
  echo "== SI bin =="
  ls -l /data/adb/storage-isolation/bin/ 2>/dev/null
  sha256sum /data/adb/storage-isolation/bin/* 2>/dev/null
} > "$OUT/02-si.txt" 2>&1

# ---------- 03 SI 配置原文（含包名列表；隐私说明见 README） ----------
if [ -f /data/adb/storage-isolation/configuration.json ]; then
  cp /data/adb/storage-isolation/configuration.json "$OUT/03-si-configuration.json" 2>/dev/null
  say "已收集 SI 配置（含包名清单，仅本地；发回前可自查）"
else
  say "未找到 SI 配置 /data/adb/storage-isolation/configuration.json"
fi

# ---------- 04 用户列表 ----------
# pm/cmd 偶尔会因系统繁忙失败（Failed transaction），重试并用 /data/user 兜底。
: > "$OUT/04-users.txt"
n=0
while [ "$n" -lt 3 ]; do
  run_retry pm list users >> "$OUT/04-users.txt" 2>&1 && break
  n=$((n + 1))
  sleep 1
done
run_retry cmd user list >> "$OUT/04-users.txt" 2>&1
ls -l /data/user >> "$OUT/04-users.txt" 2>&1
CLONE_USERS=$(sed -n 's/.*UserInfo{\([0-9][0-9]*\):.*/\1/p' "$OUT/04-users.txt" 2>/dev/null | grep -v '^0$' | sort -u | tr '\n' ' ')
if [ -z "${CLONE_USERS:-}" ]; then
  # pm 失败/输出格式未知时，用 /data/user/<id> 目录兜底（root 一定有权限）
  CLONE_USERS=$(ls /data/user 2>/dev/null | sed -n '/^[0-9][0-9]*$/p' | grep -v '^0$' | sort -n | tr '\n' ' ')
fi
[ -n "${CLONE_USERS:-}" ] || CLONE_USERS=""
ALL_USERS="0 $CLONE_USERS"
say "用户: 机主 0；非机主/分身候选: ${CLONE_USERS:-无}"

# ---------- 05 各用户包列表 ----------
for U in $ALL_USERS; do
  run_retry pm list packages --user "$U" 2>/dev/null | sed 's/^package://' | sort > "$OUT/05-packages-user$U.txt"
done

# ---------- 05b 分身第三方应用（自动目标） ----------
for U in $CLONE_USERS; do
  run_retry pm list packages -3 --user "$U" 2>/dev/null | sed 's/^package://' | sort -u > "$OUT/tmp-clone3-$U.txt"
done
cat "$OUT"/tmp-clone3-*.txt 2>/dev/null | sort -u > "$OUT/06-clone-thirdparty.txt"
rm -f "$OUT"/tmp-clone3-*.txt 2>/dev/null

if [ -z "${PKGS#" "}" ]; then
  # 未指定就自动使用分身第三方应用（最多 20 个）作为目标；微信优先。
  PKGS=$(head -20 "$OUT/06-clone-thirdparty.txt" 2>/dev/null | tr '\n' ' ')
  PKGS=" $PKGS"
  if grep -qx 'com.tencent.mm' "$OUT/06-clone-thirdparty.txt" 2>/dev/null; then
    PKGS="$PKGS com.tencent.mm"
  fi
  say "未指定 --pkg；自动使用分身第三方应用（$(wc -l < "$OUT/06-clone-thirdparty.txt" 2>/dev/null | tr -d ' ') 项，最多取 20）"
fi
PKGS=$(printf '%s\n' $PKGS 2>/dev/null | sed '/^[[:space:]]*$/d' | sort -u | tr '\n' ' ')
PKGS=" $PKGS"

# ---------- 07 SI 配置中目标包条目 ----------
# 新版 SI 的 configuration.json 是单行紧凑 JSON；按 "},{" 切块后匹配包名。
# 若对方是缩进格式，同样提供 -n 上下文兜底。
extract_pkg_entry() {
  _p=$1
  # 新版 SI 的 configuration.json 是单行紧凑 JSON：先截出 packages 数组再按对象切。
  awk -v want="$_p" '{
    idx = index($0, "\"packages\":[");
    if (idx == 0) next;
    s = substr($0, idx + 12);
    n = split(s, a, "\\},\\{");
    for (i = 1; i <= n; i++) {
      chunk = a[i];
      if (i > 1) chunk = "{" chunk;
      if (index(chunk, "\"package_name\":\"" want "\"") > 0) print chunk;
    }
  }' /data/adb/storage-isolation/configuration.json 2>/dev/null
}
{
  if [ -f /data/adb/storage-isolation/configuration.json ]; then
    for P in $(printf '%s\n' $PKGS "$PROBE_PKG" | sed '/^[[:space:]]*$/d' | sort -u); do
      echo "== $P =="
      _hits=$(extract_pkg_entry "$P")
      if [ -n "$_hits" ]; then
        printf '%s\n' "$_hits"
      else
        grep -n -B8 -A4 -F "\"package_name\": \"$P\"" \
          /data/adb/storage-isolation/configuration.json 2>/dev/null
      fi
      echo
    done
  fi
} > "$OUT/07-si-config-entries.txt" 2>&1

# ---------- 08 目标包权限 / appops ----------
{
  for P in $PKGS $PROBE_PKG; do
    [ -n "$P" ] || continue
    for U in $ALL_USERS; do
      echo "== $P  user=$U =="
      run_retry pm path --user "$U" "$P" 2>/dev/null
      run_retry appops get "$P" MANAGE_EXTERNAL_STORAGE --user "$U" 2>/dev/null
      run_retry appops get "$P" READ_MEDIA_IMAGES --user "$U" 2>/dev/null
      run_retry appops get "$P" READ_MEDIA_VISUAL_USER_SELECTED --user "$U" 2>/dev/null
      run_retry appops get "$P" READ_EXTERNAL_STORAGE --user "$U" 2>/dev/null
      echo
    done
  done
} > "$OUT/08-appops.txt" 2>&1

# ---------- 09 探针安装状态 ----------
{
  for U in $ALL_USERS; do
    if grep -qx "$PROBE_PKG" "$OUT/05-packages-user$U.txt" 2>/dev/null; then
      echo "user=$U probe=installed $(run_retry pm path --user "$U" "$PROBE_PKG" 2>/dev/null | head -1)"
    else
      echo "user=$U probe=NOT_INSTALLED"
    fi
  done
} > "$OUT/09-probe-installed.txt" 2>&1

# ---------- 10 启动探针并收集报告 ----------
# 探针会写两份：外部 files/fullprobe-<ts>.txt + 内部镜像 fullprobe-<ts>.mirror.txt。
# 只收一份（优先内部 mirror，避免重复），每个用户最多 3 份最新报告。
collect_report() { # $1=user $2=report path
  _u=$1
  _f=$2
  _base=$(basename "$_f")
  case "$_base" in
    *.mirror.txt) ;;
    *) _mirror="/data/user/$_u/$PROBE_PKG/files/$_base.mirror.txt"
       [ -f "$_mirror" ] && _f=$_mirror ;;
  esac
  cp "$_f" "$OUT/10-probe-user$_u-$(basename "$_f")" 2>/dev/null     && say "user $_u 探针报告: $(basename "$_f")"
}

if [ "$START_PROBE" = "1" ]; then
  for U in $ALL_USERS; do
    grep -qx "$PROBE_PKG" "$OUT/05-packages-user$U.txt" 2>/dev/null || continue
    say "启动探针 App user=$U（先 force-stop 保证冷启动自动执行）..."
    am force-stop --user "$U" "$PROBE_PKG" >/dev/null 2>&1
    sleep 1
    MARK=$OUT/.probe-mark-$U
    : > "$MARK" 2>/dev/null
    am start --user "$U" -n "$PROBE_PKG/.MainActivity" >/dev/null 2>&1
    n=0
    report=""
    while [ "$n" -lt 20 ]; do
      sleep 2
      n=$((n + 1))
      report=$(find "/data/user/$U/$PROBE_PKG/files" "/storage/emulated/$U/Android/data/$PROBE_PKG/files" \
        -name 'fullprobe-*.txt' -newer "$MARK" 2>/dev/null | head -1)
      [ -n "$report" ] && break
    done
    if [ -n "$report" ]; then
      # 探针是先建文件再边跑边写；必须等文件末尾出现 DONE| 才算完整。
      n=0
      while [ "$n" -lt 45 ]; do
        grep -q '^DONE|' "$report" 2>/dev/null && break
        sleep 2
        n=$((n + 1))
      done
      if grep -q '^DONE|' "$report" 2>/dev/null; then
        collect_report "$U" "$report"
      else
        cp "$report" "$OUT/10-probe-user$U-INCOMPLETE-$(basename "$report")" 2>/dev/null
        say "user $U 探针报告 90s 内未完成，已按不完整收集（可稍后重跑）"
      fi
    else
      say "user $U 未生成探针报告（可能未授权媒体权限 / 被系统拦截 / 分身未安装该 App）"
    fi
    rm -f "$MARK" 2>/dev/null
  done
else
  say "按 --no-start 跳过启动探针（收集最近 24 小时内已完成报告，每用户最多 3 份）"
  for U in $ALL_USERS; do
    n=0
    for f in $(find "/data/user/$U/$PROBE_PKG/files" -name 'fullprobe-*.mirror.txt' -mmin -1440 2>/dev/null \
                 | sort -r); do
      [ "$n" -ge 3 ] && break
      grep -q '^DONE|' "$f" 2>/dev/null || continue
      collect_report "$U" "$f"
      n=$((n + 1))
    done
    if [ "$n" = "0" ]; then
      for f in $(find "/storage/emulated/$U/Android/data/$PROBE_PKG/files" -name 'fullprobe-*.txt' -mmin -1440 2>/dev/null \
                   | sort -r); do
        [ "$n" -ge 3 ] && break
        grep -q '^DONE|' "$f" 2>/dev/null || continue
        collect_report "$U" "$f"
        n=$((n + 1))
      done
    fi
  done
fi

# ---------- 11 分身进程挂载视图 ----------
{
  SEEN_PIDS=""
  for P in $PKGS "$PROBE_PKG"; do
    [ -n "$P" ] || continue
    for pid in $(pidof "$P" 2>/dev/null); do
      case " $SEEN_PIDS " in *" $pid "*) continue ;; esac
      SEEN_PIDS="$SEEN_PIDS $pid"
      uid=$(awk '/^Uid:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null)
      [ -n "${uid:-}" ] || continue
      u=$((uid / 100000))
      echo "== pkg=$P pid=$pid uid=$uid user=$u =="
      grep -E ' /storage/emulated( |/)| /mnt/user/' "/proc/$pid/mountinfo" 2>/dev/null | head -40
      echo
    done
  done
} > "$OUT/11-mounts.txt" 2>&1

# ---------- 12 真实存储目录概况（root 视角） ----------
{
  for U in $ALL_USERS; do
    for D in DCIM DCIM/Camera Pictures Download Documents Movies Music; do
      P="/storage/emulated/$U/$D"
      if [ -d "$P" ]; then
        tot=$(ls -A "$P" 2>/dev/null | wc -l | tr -d ' ')
        img=$(find "$P" -maxdepth 1 -type f \
          \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.gif' \
             -o -iname '*.webp' -o -iname '*.heic' -o -iname '*.mp4' -o -iname '*.mov' \) \
          2>/dev/null | wc -l | tr -d ' ')
        echo "user=$U dir=$D entries=$tot media=$img"
      else
        echo "user=$U dir=$D MISSING"
      fi
    done
  done
} > "$OUT/12-storage-overview.txt" 2>&1

# ---------- 13 logcat 过滤快照 ----------
logcat -d -t 200000 2>/dev/null \
  | grep -E 'StorageRedirect|StorageRedirectNative|MultiApp|MediaProvider|SI provider guard|dev\.si\.dcimgrid|com\.tencent\.mm' \
  | tail -2000 > "$OUT/13-logcat.txt" 2>&1

# ---------- 14 摘要 ----------
{
  echo "clone-diag summary $TS"
  echo "device: $(getprop ro.product.model 2>/dev/null) $(getprop ro.build.version.release 2>/dev/null) SDK $(getprop ro.build.version.sdk 2>/dev/null)"
  echo "fingerprint: $(getprop ro.build.fingerprint 2>/dev/null)"
  echo "clone users:${CLONE_USERS:- none}"
  echo "targets:${PKGS:- none}"
  echo
  echo "== 探针安装 =="
  cat "$OUT/09-probe-installed.txt" 2>/dev/null
  echo
  echo "== 探针报告关键行 =="
  for f in "$OUT"/10-probe-*; do
    [ -f "$f" ] || continue
    echo "--- $(basename "$f")"
    grep -E '^(UID|PID|VERSION_NAME|SUMMARY|CLONE)' "$f" 2>/dev/null | head -10
    grep '^TEST|G|' "$f" 2>/dev/null | head -30
  done
  echo
  echo "== 分身挂载（11-mounts.txt 摘要） =="
  grep -E "^== pkg=" "$OUT/11-mounts.txt" 2>/dev/null | head -10
  echo
  echo "== SI 配置条目（07） =="
  head -40 "$OUT/07-si-config-entries.txt" 2>/dev/null
} > "$OUT/14-summary.txt" 2>&1

# ---------- 15 打包 ----------
BASENAME=$(basename "$OUT")
( cd "$BASE_DIR" && tar -cf "clone-diag-$TS.tar" "$BASENAME" 2>/dev/null )
if [ -f "$BASE_DIR/clone-diag-$TS.tar" ]; then
  say "打包完成: $BASE_DIR/clone-diag-$TS.tar"
fi
say "输出目录: $OUT"
say ""
say "下一步："
say "  1) 把上面目录（或同名 .tar）发回；"
say "  2) 附 3 张截图：SI 应用列表里的分身应用、分身 App 的图片选择器、SI「自定义文件夹」选择器；"
say "  3) 说明设备/ROM/Android 版本，以及是否只在分身里出现。"

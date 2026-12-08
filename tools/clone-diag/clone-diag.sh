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
#   --install-probe 可选：探针未装到分身用户时，用包内 APK 为 clone 用户安装一次
#                  （默认不装；会弹系统安装确认，用户可拒绝）。
#   -h, --help     显示帮助。
#
# 只读：不改系统设置、不改 SI 配置、不上传、不删除任何用户数据；
# 唯一动作是启动 DCIMGrid 探针 App 生成报告（可选 --install-probe 安装探针分身），
# 然后在症状现场抓截图/UI dump/命名空间证据并打包。
set -u
LC_ALL=C

TS=$(date +%Y%m%d-%H%M%S)
KIT_VERSION=1.5
BASE_DIR=/sdcard/Download/DSH-Go
OUT=$BASE_DIR/clone-diag-$TS
PKGS=""
START_PROBE=1
INSTALL_PROBE=0
PROBE_PKG=dev.si.dcimgrid
PROBE_VER=1.5-cloneprobe

usage() {
  cat <<'EOF'
用法: sh clone-diag.sh [--pkg <包名>]... [--no-start] [--install-probe]
  --pkg <包名>   重点收集的分身应用（可多次）
  --no-start     不自动启动探针 App
  --install-probe 可选：为未安装探针的 clone 用户安装探针（包内 APK）
  -h, --help     显示本帮助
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
    --install-probe) INSTALL_PROBE=1 ;;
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
say "== clone-diag kit v$KIT_VERSION $TS start =="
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
ls -l /data/user >> "$OUT/04-users.txt" 2>&1
run_retry cmd user list >> "$OUT/04-users.txt" 2>&1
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
  _f=/data/adb/storage-isolation/configuration.json
  # 单行紧凑 JSON：用 grep -o 精确抓出该包的完整对象（mount_dirs 只有一层没嵌套对象）。
  _obj=$(grep -o -E "\{\"mount_dirs\":\{[^{}]*\},\"package_name\":\"$_p\"[^{}]*\"user_id\":[0-9]+\}" "$_f" 2>/dev/null)
  if [ -n "$_obj" ]; then
    printf '%s\n' "$_obj"
    return 0
  fi
  # 兜底：缩进 JSON / 非标准格式用上下文 grep（原文 03 仍完整保留，可事后解析）
  grep -n -B8 -A4 -F "\"package_name\": \"$_p\"" "$_f" 2>/dev/null
}
{
  if [ -f /data/adb/storage-isolation/configuration.json ]; then
    for P in $(printf '%s\n' $PKGS "$PROBE_PKG" | sed '/^[[:space:]]*$/d' | sort -u); do
      echo "== $P =="
      extract_pkg_entry "$P"
      echo
    done
  fi
} > "$OUT/07-si-config-entries.txt" 2>&1

# ---------- 07b 可选：为 clone 用户安装探针（--install-probe） ----------
if [ "$INSTALL_PROBE" = "1" ]; then
  _apk_src="$(dirname "$0")/DCIMGrid-cloneprobe.apk"
  if [ -f "$_apk_src" ]; then
    cp "$_apk_src" /data/local/tmp/cloneprobe-install.apk 2>/dev/null
    for U in $CLONE_USERS; do
      if ! grep -qx "$PROBE_PKG" "$OUT/05-packages-user$U.txt" 2>/dev/null; then
        say "尝试为 clone 用户 $U 安装探针（--install-probe，会弹系统确认）..."
        if run_retry pm install -r --user "$U" /data/local/tmp/cloneprobe-install.apk > "$OUT/install-probe-user$U.log" 2>&1; then
          echo "$PROBE_PKG" >> "$OUT/05-packages-user$U.txt"
          sort -u "$OUT/05-packages-user$U.txt" > "$OUT/05-packages-user$U.txt.tmp" 2>/dev/null
          mv "$OUT/05-packages-user$U.txt.tmp" "$OUT/05-packages-user$U.txt" 2>/dev/null
          say "clone 用户 $U 探针安装成功"
        else
          say "clone 用户 $U 探针安装失败（见 install-probe-user$U.log）；请按 README 在系统「应用分身」里手动创建探针分身"
        fi
      fi
    done
    rm -f /data/local/tmp/cloneprobe-install.apk 2>/dev/null
  else
    say "未找到 DCIMGrid-cloneprobe.apk（需与脚本同目录），跳过 --install-probe"
  fi
fi

# ---------- 08 目标包权限 / appops ----------
{
  for P in $PKGS $PROBE_PKG; do
    [ -n "$P" ] || continue
    for U in $ALL_USERS; do
      if ! grep -qx "$P" "$OUT/05-packages-user$U.txt" 2>/dev/null; then
        echo "== $P  user=$U =="
        echo "NOT_INSTALLED（该用户未安装此包，跳过 appops）"
        echo
        continue
      fi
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

# ---------- 15 症状现场快照（必须在启动探针之前） ----------
# 调 bug 时应在「图片选择器空占位」或「SI 自定义文件夹选择器」界面上运行本脚本；
# 这里把前台 Activity、截图、UI dump、SI/文档选择器进程的 user/root 落成机读证据。
{
  echo "== date =="; date
  echo "== top activity =="
  timeout 10 dumpsys activity activities 2>/dev/null | grep -E "mResumedActivity|topResumedActivity|mFocusedApp|mLastPausedActivity" | head -10
  echo "== window focus =="
  timeout 10 dumpsys window windows 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | head -6
  echo "== 选择器/文档/SI 相关进程 =="
  ps -A -o PID,USER,ARGS 2>/dev/null | grep -E "moe\.shizuku\.redirectstorage|documentsui|photopicker|providers\.media|ExternalStorage" | grep -v grep
} > "$OUT/15-ui-state.txt" 2>&1
if command -v screencap >/dev/null 2>&1; then
  timeout 12 screencap -p "$OUT/15-ui-start.png" 2>/dev/null && say "已抓当前屏幕: 15-ui-start.png"
fi
if command -v uiautomator >/dev/null 2>&1; then
  ( timeout 20 uiautomator dump "$OUT/15-ui-dump.xml" >/dev/null 2>&1 ) && say "已抓 UI dump: 15-ui-dump.xml" || say "uiautomator dump 失败（可跳过）"
fi
{
  _si_ui_seen=0
  for pid in $(pidof moe.shizuku.redirectstorage 2>/dev/null); do
    _si_ui_seen=1
    echo "== SI UI pid=$pid =="
    awk '/^Uid:|^Name:/{print}' "/proc/$pid/status" 2>/dev/null
    echo "root: $(readlink "/proc/$pid/root" 2>/dev/null)"
    grep -E ' /storage/emulated( |/)| /mnt/user/' "/proc/$pid/mountinfo" 2>/dev/null | head -30
  done
  _pick_pids="$(pidof com.android.documentsui 2>/dev/null) $(pidof com.google.android.photopicker 2>/dev/null) $(pidof com.android.photopicker 2>/dev/null)"
  for pid in $_pick_pids; do
    [ -n "$pid" ] || continue
    echo "== picker pid=$pid =="
    awk '/^Uid:|^Name:/{print}' "/proc/$pid/status" 2>/dev/null
    echo "root: $(readlink "/proc/$pid/root" 2>/dev/null)"
    grep -E ' /storage/emulated( |/)| /mnt/user/' "/proc/$pid/mountinfo" 2>/dev/null | head -30
  done
  [ "$_si_ui_seen" = "0" ] && echo "SI_UI_NOT_RUNNING（如需症状3证据，请在 SI「自定义文件夹」选择器界面运行本脚本）"
} > "$OUT/15-ui-process.txt" 2>&1

# ---------- 16 关键日志（收集前） ----------
CRIT_RE='StorageRedirect|StorageRedirectNative|MultiApp|MediaProvider|SI provider guard|Filtering owner|CrossUser|PhotoPicker|DocumentsUI|ExternalStorageProvider|Picker|Permission Denial|EACCES'
timeout 20 logcat -b all -d -v threadtime 2>/dev/null | grep -E "$CRIT_RE" | tail -4000 > "$OUT/16-critical-logcat-before.txt" 2>&1
[ -s "$OUT/16-critical-logcat-before.txt" ] || \
  timeout 20 logcat -d -v threadtime 2>/dev/null | grep -E "$CRIT_RE" | tail -4000 > "$OUT/16-critical-logcat-before.txt" 2>&1
say "关键日志(前): $(wc -l < "$OUT/16-critical-logcat-before.txt" 2>/dev/null | tr -d ' ') 行"

# ---------- 10 启动探针并收集报告 ----------
# 探针会写两份：外部 files/fullprobe-<ts>.txt + 内部镜像 fullprobe-<ts>.mirror.txt。
# 只收一份（优先内部 mirror，避免重复），每个用户最多 3 份最新报告。
collect_report() { # $1=user $2=report path
  _u=$1
  _f=$2
  _base=$(basename "$_f")
  case "$_base" in
    *.mirror.txt) ;;
    *) _mirror="/data/user/$_u/$PROBE_PKG/files/${_base%.txt}.mirror.txt"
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

# ---------- 11 目标进程命名空间/挂载/实读（分身视角证据） ----------
# 关键：不能只看探针自己的视图，要读目标分身应用进程的 /proc/<pid>/root。
{
  SEEN_PIDS=""
  for P in $PKGS "$PROBE_PKG"; do
    [ -n "$P" ] || continue
    _hits=$(ps -A -o PID,ARGS 2>/dev/null | grep -F "$P" | grep -v grep | awk '{print $1}')
    if [ -z "$_hits" ]; then
      echo "TARGET_NOT_RUNNING pkg=$P（请让目标分身应用保持前台/存活后重跑）"
    fi
    for pid in $_hits; do
      case " $SEEN_PIDS " in *" $pid "*) continue ;; esac
      SEEN_PIDS="$SEEN_PIDS $pid"
      [ -d "/proc/$pid" ] || continue
      uid=$(awk '/^Uid:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null)
      [ -n "${uid:-}" ] || continue
      u=$((uid / 100000))
      echo "== pkg=$P pid=$pid uid=$uid user=$u =="
      echo "ns: $(readlink "/proc/$pid/ns/mnt" 2>/dev/null)"
      echo "root: $(readlink "/proc/$pid/root" 2>/dev/null)"
      echo "-- mountinfo storage --"
      grep -E ' /storage/emulated( |/)| /mnt/user/' "/proc/$pid/mountinfo" 2>/dev/null
      for D in DCIM Pictures Download; do
        for BASE in /storage/emulated/0 "/storage/emulated/$u" /storage/emulated/999; do
          RP="/proc/$pid/root$BASE/$D"
          if [ -d "$RP" ]; then
            N=$(ls -A "$RP" 2>/dev/null | wc -l | tr -d ' ')
            IMG=$(find "$RP" -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.gif' -o -iname '*.webp' -o -iname '*.heic' \) 2>/dev/null | wc -l | tr -d ' ')
            NAMES=$(ls -A "$RP" 2>/dev/null | head -5 | tr '\n' ',')
            echo "read|pid=$pid|path=$BASE/$D|exists=true|entries=$N|media=$IMG|names=${NAMES:-empty}"
          else
            echo "read|pid=$pid|path=$BASE/$D|exists=false"
          fi
        done
      done
      echo
    done
  done
  # SI 服务端/守护进程视图（症状 3 的参考）
  for _pm in storage_isolation storage_isolation_daemon; do
    for pid in $(pidof "$_pm" 2>/dev/null); do
      echo "== si-proc $_pm pid=$pid =="
      echo "root: $(readlink "/proc/$pid/root" 2>/dev/null)"
      grep -E ' /storage/emulated( |/)| /mnt/user/' "/proc/$pid/mountinfo" 2>/dev/null | head -30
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

# ---------- 13 应用上下文日志（目标应用 + 探针） ----------
_PAT='dev\\.si\\.dcimgrid|DCIMGridFull|DCIMGride'
for P in $PKGS; do
  [ -n "$P" ] || continue
  _PAT="$_PAT|$(printf '%s' "$P" | sed 's/\./\\./g')"
done
timeout 20 logcat -b all -d -v threadtime 2>/dev/null | grep -E "$_PAT" | tail -4000 > "$OUT/13-app-logcat.txt" 2>&1
[ -s "$OUT/13-app-logcat.txt" ] || \
  timeout 20 logcat -d -v threadtime 2>/dev/null | grep -E "$_PAT" | tail -2000 > "$OUT/13-app-logcat.txt" 2>&1

# ---------- 18 关键日志（收集后） ----------
timeout 20 logcat -b all -d -v threadtime 2>/dev/null | grep -E "$CRIT_RE" | tail -4000 > "$OUT/18-critical-logcat-after.txt" 2>&1
[ -s "$OUT/18-critical-logcat-after.txt" ] || \
  timeout 20 logcat -d -v threadtime 2>/dev/null | grep -E "$CRIT_RE" | tail -4000 > "$OUT/18-critical-logcat-after.txt" 2>&1
say "关键日志(后): $(wc -l < "$OUT/18-critical-logcat-after.txt" 2>/dev/null | tr -d ' ') 行"

# ---------- 14 摘要（关键行优先，避免判读时翻大文件） ----------
{
  echo "clone-diag kit v$KIT_VERSION summary $TS"
  echo "script_sha256: $(sha256sum "$0" 2>/dev/null | awk '{print $1}')"
  echo "device: $(getprop ro.product.model 2>/dev/null) $(getprop ro.build.version.release 2>/dev/null) SDK $(getprop ro.build.version.sdk 2>/dev/null)"
  echo "fingerprint: $(getprop ro.build.fingerprint 2>/dev/null)"
  echo "clone users:${CLONE_USERS:- none}"
  echo "targets:${PKGS:- none}"
  echo
  echo "== 探针安装 =="
  cat "$OUT/09-probe-installed.txt" 2>/dev/null
  echo
  echo "== 探针报告（完整性/版本/权限基线/CLONE 行） =="
  for U in $ALL_USERS; do
    _has=0
    for f in "$OUT"/10-probe-user$U-*; do
      [ -f "$f" ] || continue
      case "$f" in
        *INCOMPLETE*) echo "REPORT_INCOMPLETE user=$U file=$(basename "$f")（请重跑）"; continue ;;
      esac
      _has=1
      echo "--- $(basename "$f")"
      grep -E '^(START|REASON|VERSION_NAME|UID|PID|SUMMARY|CLONE)' "$f" 2>/dev/null | head -12
      grep -E '^TEST\|A\|(isExternalStorageManager|perm|appops)' "$f" 2>/dev/null | head -14
      grep -q '^DONE|' "$f" 2>/dev/null || echo "REPORT_NO_DONE user=$U file=$(basename "$f")"
      grep -q '^TEST|FATAL|' "$f" 2>/dev/null && echo "REPORT_HAS_FATAL user=$U（报告异常中断，G 段可能不完整）"
      grep -q "^VERSION_NAME|$PROBE_VER" "$f" 2>/dev/null || echo "OLD_PROBE_VERSION user=$U（期望 $PROBE_VER，请重装 kit 内探针）"
      echo "[G 段]"
      grep '^TEST|G|' "$f" 2>/dev/null | head -80
    done
    if [ "$U" != "0" ] && [ "$_has" = "0" ]; then
      echo "CLONE_PROBE_MISSING user=$U（症状2 的 MediaStore 证据缺失：请按 README 在系统应用分身里安装/打开 1.4-cloneprobe，并允许媒体权限）"
    fi
  done
  echo
  echo "== 目标进程命名空间/挂载/实读（11） =="
  grep -E '^== pkg=|^== si-proc|^TARGET_NOT_RUNNING|^read\|' "$OUT/11-mounts.txt" 2>/dev/null | head -150
  echo
  echo "== 症状现场（15，必须是在选择器/空占位界面时运行） =="
  head -25 "$OUT/15-ui-state.txt" 2>/dev/null
  [ -f "$OUT/15-ui-start.png" ] && echo "screenshot: 15-ui-start.png"
  [ -f "$OUT/15-ui-dump.xml" ] && echo "uiautomator: 15-ui-dump.xml"
  grep -E '^== (SI UI|picker) pid=' "$OUT/15-ui-process.txt" 2>/dev/null | head -10
  echo
  echo "== SI 配置条目（07；完整原文见 03） =="
  head -60 "$OUT/07-si-config-entries.txt" 2>/dev/null
  echo
  echo "== 关键日志 =="
  echo "16-critical-logcat-before: $(wc -l < "$OUT/16-critical-logcat-before.txt" 2>/dev/null | tr -d ' ') 行"
  echo "18-critical-logcat-after : $(wc -l < "$OUT/18-critical-logcat-after.txt" 2>/dev/null | tr -d ' ') 行"
  for k in 'Filtering owner' 'CrossUser' 'PhotoPicker' 'DocumentsUI' 'ExternalStorageProvider' 'StorageRedirectNative'; do
    c=$(grep -c -F "$k" "$OUT/16-critical-logcat-before.txt" 2>/dev/null)
    [ -n "$c" ] && echo "16: $k = $c"
  done
  echo "16 最后 15 条关键行："
  tail -15 "$OUT/16-critical-logcat-before.txt" 2>/dev/null
  echo
  echo "== 采集物清单 =="
  ls -la "$OUT" 2>/dev/null | head -40
} > "$OUT/14-summary.txt" 2>&1

# ---------- 19 打包 ----------
BASENAME=$(basename "$OUT")
( cd "$BASE_DIR" && tar -cf "clone-diag-$TS.tar" "$BASENAME" 2>/dev/null )
if [ -f "$BASE_DIR/clone-diag-$TS.tar" ]; then
  say "打包完成: $BASE_DIR/clone-diag-$TS.tar"
fi
say "输出目录: $OUT"
say ""
say "下一步："
say "  1) 把上面目录（或同名 .tar）发回；"
say "  2) 附 3 张截图：SI 应用列表里的分身应用、分身 App 的图片选择器（含路径/面包屑）、SI「自定义文件夹」选择器；"
say "  3) 说明设备/ROM/Android 版本，以及是否只在分身里出现；"
say "  4) 对照用例 E 时请先跑本脚本、再关闭分身隔离、再跑一次本脚本，两个目录一起发回。"

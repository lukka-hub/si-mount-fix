#!/system/bin/sh
# si-diag.sh — si-mount-fix 一键只读体检（给用户跑，一次打印全部信息）
#
# 用法（root）：
#   sh /path/to/si-diag.sh
#   sh /path/to/si-diag.sh --full-config
#   sh /path/to/si-diag.sh --guard-mode log|0|1
#   sh /path/to/si-diag.sh --out /sdcard/Download/my-diag
#
# MT 管理器：
#   1. 把本文件放到 /sdcard/Download/si-diag.sh（保持 UTF-8 无 BOM、LF 换行）
#   2. MT 里长按文件 → 打开方式 → Shell / 执行脚本，勾选 root；
#      或打开 MT 终端，先执行 su，再执行
#         sh /sdcard/Download/si-diag.sh
#   3. 终端输出会被完整写进 report.txt；太长时直接长按 report.txt → 分享
#
# 默认：只读，不改任何状态；报告同时打印到屏幕并保存到
#       /sdcard/Download/si-diag-<时间>/report.txt
# --guard-mode：显式切换 persist.si_mount_fix.provider_guard 并重启
#               AOSP 的 com.android.providers.media.module 或 GMS 的
#               com.google.android.providers.media.module，用于 log/0/1 三态 A/B；
#               测完请务必 --guard-mode 1 恢复。
# --full-config：把 configuration.json 原样打进报告（含包名/路径），
#               只在私下发作者，不要发公开群。

PATH=/system/bin:/system/xbin:/product/bin:$PATH
export PATH
LC_ALL=C
export LC_ALL

MOD=${SI_MOD:-/data/adb/modules/si-mount-fix}
DATA=${SI_DATA:-/data/adb/si-mount-fix}
ZMOD=/data/adb/modules/zygisk-storage-isolation
SIAPP=moe.shizuku.redirectstorage
CONF=/data/adb/storage-isolation/configuration.json
TS=$(date +%Y%m%d-%H%M%S)
BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
MP_PKGS="com.android.providers.media.module com.google.android.providers.media.module com.android.providers.media com.samsung.android.providers.media com.android.providers.downloads com.google.android.providers.downloads android.process.media"
mp_pids() {
    for _k in $MP_PKGS; do
        _p=$(pidof "$_k" 2>/dev/null)
        [ -n "$_p" ] && printf '%s\n' "$_p"
    done | tr ' ' '\n' | awk 'NF && !seen[$0]++'
}
MP_PIDS=$(mp_pids)

FULL_CONFIG=0
GUARD_MODE=""
OUT_DIR=""
APP_PKG=""
TAG=""
TARGET_PATH=""

usage() {
    cat <<'EOF'
用法：sh si-diag.sh [选项]
  --full-config        包含 configuration.json 原文（含包名，慎发）
  --guard-mode MODE    切换 provider_guard 到 log/0/1，并重启 MediaProvider
  --app PKG            附加 App 维度：pid/uid/版本/mountinfo/相关 logcat
  --path PATH          打印该文件夹的 ls/readlink/df/mount 事实（判断 SD/UUID）
  --tag before|after   开机 before/after 两次跑时给报告目录加标签
  --out DIR            指定输出目录
  -h, --help           显示帮助

MT 管理器：把脚本放 /sdcard/Download/，长按 → 打开方式 → Shell/执行脚本（勾选 root）；
或 MT 终端先 su，再 sh /sdcard/Download/si-diag.sh。终端太长时直接分享 report.txt。
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --full-config) FULL_CONFIG=1; shift ;;
        --guard-mode)
            [ "$#" -ge 2 ] || { echo "--guard-mode 需要 log/0/1"; exit 2; }
            GUARD_MODE=$2; shift 2 ;;
        --app)
            [ "$#" -ge 2 ] || { echo "--app 需要包名"; exit 2; }
            APP_PKG=$2; shift 2 ;;
        --path)
            [ "$#" -ge 2 ] || { echo "--path 需要路径"; exit 2; }
            TARGET_PATH=$2; shift 2 ;;
        --tag)
            [ "$#" -ge 2 ] || { echo "--tag 需要 before/after 等标签"; exit 2; }
            TAG=$2; shift 2 ;;
        --out)
            [ "$#" -ge 2 ] || { echo "--out 需要目录"; exit 2; }
            OUT_DIR=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数：$1"; usage; exit 2 ;;
    esac
done

case "$GUARD_MODE" in
    ''|log|0|1) ;;
    *) echo "--guard-mode 只接受 log/0/1"; exit 2 ;;
esac
case "$TAG" in
    '') ;;
    *[!A-Za-z0-9_.-]*) echo "--tag 只接受字母数字 _ . -"; exit 2 ;;
esac

if [ -n "$OUT_DIR" ]; then
    OUT=$OUT_DIR
elif [ -n "$TAG" ]; then
    OUT=/sdcard/Download/si-diag-$TAG-$TS
else
    OUT=/sdcard/Download/si-diag-$TS
fi
mkdir -p "$OUT" 2>/dev/null || OUT=/data/local/tmp/si-diag-${TAG:+$TAG-}$TS
mkdir -p "$OUT" 2>/dev/null || { echo "无法创建输出目录：$OUT"; exit 1; }
REPORT=$OUT/report.txt
SRHOOK_FILE=$OUT/srhook-full.txt
SRMEDIA_FILE=$OUT/srmediaprovider.txt
# --out 指向已存在报告时不要覆盖，自动加时间戳
if [ -e "$REPORT" ]; then
    REPORT=$OUT/report-$TS.txt
    SRHOOK_FILE=$OUT/srhook-full-$TS.txt
    SRMEDIA_FILE=$OUT/srmediaprovider-$TS.txt
fi
: > "$REPORT" 2>/dev/null || { echo "无法写入：$REPORT"; exit 1; }
: > "$SRHOOK_FILE" 2>/dev/null
: > "$SRMEDIA_FILE" 2>/dev/null
APP_UID=""
if [ -n "$APP_PKG" ]; then
    APP_UID=$(dumpsys package "$APP_PKG" 2>/dev/null | sed -n "s/.*userId=//p" | head -1)
fi
export MOD DATA ZMOD SIAPP CONF REPORT SRHOOK_FILE SRMEDIA_FILE APP_PKG TAG TARGET_PATH BOOT_ID MP_PKGS MP_PIDS APP_UID

# 没有 tee 时退化为“打印 + 追加到 report”（MT 的精简 busybox 可能没有 tee）
if ! command -v tee >/dev/null 2>&1; then
    tee() {
        while IFS= read -r _line; do
            printf '%s\n' "$_line"
            printf '%s\n' "$_line" >> "$REPORT"
        done
    }
fi

say() { printf '%s\n' "$*" | tee -a "$REPORT"; }
sec() { printf '\n===== %s =====\n' "$*" | tee -a "$REPORT"; }
runs() { # runs "标题" "命令字符串"
    _t=$1
    _c=$2
    sec "$_t"
    sh -c "$_c" 2>&1 | tee -a "$REPORT"
}

say "si-diag 开始：$(date '+%Y-%m-%d %H:%M:%S %z')"
say "输出目录：$OUT"
say "本次模式：full-config=$FULL_CONFIG guard-mode=${GUARD_MODE:-none} tag=${TAG:-none} app=${APP_PKG:-none} path=${TARGET_PATH:-none}"
say "boot_id=$BOOT_ID"
say "输出很长，最终以 report.txt + srhook-full.txt 为准；MT 终端截断时直接分享这两个文件。"

if [ "$FULL_CONFIG" = 1 ] || [ -n "$APP_PKG" ] || [ -n "$TARGET_PATH" ]; then
    say "隐私提醒：本次报告包含 configuration.json 原文/包名/路径/日志，只私下发作者，不要发公开群。"
fi

if [ "$(id -u 2>/dev/null)" != 0 ]; then
    say "警告：当前不是 root，很多信息会缺失。"
    say "MT 管理器：请在终端先执行 su，或用“打开方式 → Shell/执行脚本”并勾选 root。"
fi

# 显式 guard 切换（默认不做）
if [ -n "$GUARD_MODE" ]; then
    _old=$(getprop persist.si_mount_fix.provider_guard 2>/dev/null)
    say "guard 切换请求：${_old:-未设置} -> $GUARD_MODE"
    if [ "$(id -u 2>/dev/null)" != 0 ]; then
        say "错误：当前不是 root，setprop/kill 不会生效；本次 guard 未切换。"
    else
        _oldpids=$(mp_pids | tr '\n' ' ')
        _setout=$(setprop persist.si_mount_fix.provider_guard "$GUARD_MODE" 2>&1)
        _setrc=$?
        [ -n "$_setout" ] && printf '%s\n' "$_setout" | tee -a "$REPORT"
        if [ "$_setrc" -ne 0 ]; then
            say "错误：setprop 执行失败（rc=$_setrc）；guard 未切换。"
        else
            _rb=$(getprop persist.si_mount_fix.provider_guard 2>/dev/null)
            say "guard property 回读=${_rb:-空}，期望=$GUARD_MODE"
            if [ "$_rb" != "$GUARD_MODE" ]; then
                say "错误：property 回读不一致；guard 未生效。"
            else
                say "旧 MediaProvider/DownloadProvider pids=${_oldpids:-none}"
                if [ -z "$_oldpids" ]; then
                    say "没有找到 media/download provider 进程；property 已改，但无法刷新进程缓存。请重启手机后再测。"
                else
                    for _p in $_oldpids; do
                        kill -9 "$_p" 2>/dev/null
                    done
                    sleep 5
                    _newpids=$(mp_pids | tr '\n' ' ')
                    say "新 provider pids=${_newpids:-none}"
                    if [ -z "$_newpids" ]; then
                        say "provider 没有自动重启；请重启手机后再测。"
                    elif [ "$_newpids" = "$_oldpids" ]; then
                        say "provider pid 未变化，旧进程可能仍缓存旧 guard；请重启手机后再测。"
                    else
                        say "guard 已切换：pids $_oldpids -> $_newpids。现在去复现，然后重新跑本脚本抓日志。"
                    fi
                fi
            fi
        fi
    fi
fi

runs "基本信息" '
date "+%Y-%m-%d %H:%M:%S %z"
echo
uptime
echo
echo "sdk=$(getprop ro.build.version.sdk)"
echo "release=$(getprop ro.build.version.release)"
echo "model=$(getprop ro.product.model)"
echo "device=$(getprop ro.product.device)"
echo "build=$(getprop ro.build.display.id)"
echo "fingerprint=$(getprop ro.build.fingerprint)"
echo "boot_completed=$(getprop sys.boot_completed)"
echo "security_patch=$(getprop ro.build.version.security_patch)"
echo "incremental=$(getprop ro.build.version.incremental)"
echo "release_or_codename=$(getprop ro.build.version.release_or_codename)"
echo "build_type=$(getprop ro.build.type) tags=$(getprop ro.build.tags)"
echo "manufacturer=$(getprop ro.product.manufacturer) brand=$(getprop ro.product.brand)"
echo "abi=$(getprop ro.product.cpu.abilist)"
echo "boot_id=$BOOT_ID"
echo "selinux=$(getenforce 2>/dev/null)"
if command -v getconf >/dev/null 2>&1; then
    echo "page_size=$(getconf PAGE_SIZE 2>/dev/null)"
elif command -v toybox >/dev/null 2>&1; then
    echo "page_size=$(toybox getconf PAGE_SIZE 2>/dev/null)"
fi
tr " " "\n" < /proc/cmdline 2>/dev/null | grep -i "page_size" | head -1
echo "kernel=$(uname -a)"
echo
id
'

runs "Root / Zygisk" '
echo "-- magisk"
magisk -v 2>/dev/null
echo "-- ksud"
ksud -V 2>/dev/null
echo "-- apd"
apd -V 2>/dev/null
echo "-- zygisk props"
getprop 2>/dev/null | grep -i zygisk
echo "-- zygisk modules"
for m in zygisksu zygisk-storage-isolation; do
    echo "## $m"
    grep -E "^(id|name|version|versionCode)=" "/data/adb/modules/$m/module.prop" 2>/dev/null
    ls -l "/data/adb/modules/$m/disable" "/data/adb/modules/$m/remove" 2>/dev/null
done
'

runs "本模块" '
echo "MOD=$MOD"
cat "$MOD/module.prop" 2>/dev/null
echo
ls -la "$MOD" 2>/dev/null | head -40
echo "-- scripts"
ls -la "$MOD/scripts" 2>/dev/null | head -30
echo "-- markers"
ls -l "$MOD/disable" "$MOD/remove" 2>/dev/null
'

runs "增强模块 main.dex" '
D="$ZMOD/main.dex"
ls -l "$D" 2>/dev/null
if [ -f "$D" ]; then
    s=$(wc -c < "$D" | tr -d " ")
    if command -v sha256sum >/dev/null 2>&1; then
        h=$(sha256sum "$D" 2>/dev/null | awk "{print \$1}")
    elif command -v busybox >/dev/null 2>&1; then
        h=$(busybox sha256sum "$D" 2>/dev/null | awk "{print \$1}")
    else
        h=""
    fi
    echo "size=$s sha256=$h"
    case "$s:$h" in
        90740:a407674bba778267bac3d50bbdf528fa72fc219f46ef0463ad91bc58a56e82b9) echo "state=original";;
        101488:5e45e38d9f847256ea505806ea5e4f2f920cba4551dec2ab74164266960d8ff9) echo "state=v2.2.5-patched";;
        101308:791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1) echo "state=v2.2.3/v2.2.4-patched";;
        101288:6e30de5a31b91e8495f9be0c91efa192c681f07b9d39ddb51234b9b472e0d321) echo "state=v2.2.3-draft-patched";;
        100172:55703d620c3deab81122651289ce77730aebda9464a75d501df0069f044d108c) echo "state=v2.2.1/v2.2.2-patched";;
        92856:2f3ca3263225d2577ab132e16dcc7273a61a80feea232b2f32e0100f6b3c8a22) echo "state=v2.1-patched";;
        99804:f7ffc4b53386a48ab48f8356569d27d88c8b41022389e180eb4a1e789fbf8258) echo "state=mid-patched";;
        88336:5413a01b6c49f360f3851af60be8820fcb8a4595d0c15697fcebac88b6d73891) echo "state=legacy-patched";;
        *) echo "state=unknown";;
    esac
fi
echo
sh "$MOD/scripts/si-patch.sh" check 2>&1
'

runs "多开支持（实验性）" '
echo "-- script"
ls -l "$MOD/scripts/si-multiapp.sh" 2>/dev/null
echo "-- check"
if [ -f "$MOD/scripts/si-multiapp.sh" ]; then
    sh "$MOD/scripts/si-multiapp.sh" check 2>&1
else
    echo "si-multiapp.sh 缺失（旧版模块）"
fi
echo "-- log tail"
tail -n 10 "$DATA/multiapp.log" 2>/dev/null
echo "-- backup"
ls -l "$DATA/multiapp-backup" 2>/dev/null
echo "-- SI 文件不可变位"
lsattr /data/adb/storage-isolation/bin/daemon-v* /data/adb/storage-isolation/bin/server-v*.dex 2>/dev/null
'

runs "SI App" '
pm list packages 2>/dev/null | grep -i redirectstorage
echo
dumpsys package "$SIAPP" 2>/dev/null | grep -E "versionName|versionCode|firstInstallTime|lastUpdateTime" | head -8
'

runs "QPR / provider 模块" '
echo "-- build props"
for k in ro.build.version.software ro.build.version.extension ro.vendor.build.security_patch ro.system_ext.build.version.sdk ro.build.version.preview_sdk ro.build.id; do
    echo "$k=$(getprop "$k" 2>/dev/null)"
done
echo "-- provider packages"
for k in com.android.providers.media.module com.google.android.providers.media.module com.android.providers.media com.samsung.android.providers.media com.android.providers.downloads com.google.android.providers.downloads; do
    echo "## $k"
    dumpsys package "$k" 2>/dev/null | grep -E "versionName|versionCode|codePath|longVersion|isApex" | head -12
done
echo "-- apex media"
ls /apex 2>/dev/null | grep -i media
'

if [ -n "$APP_PKG" ]; then
runs "App 维度：$APP_PKG" '
echo "pkg=$APP_PKG"
pm path "$APP_PKG" 2>/dev/null
echo
dumpsys package "$APP_PKG" 2>/dev/null | grep -E "versionName=|versionCode=|userId=|uid=|targetSdk=|minSdk=" | head -12
echo "app_uid=${APP_UID:-?}"
echo "-- 权限/AppOps（读取空白需排除权限因素）"
dumpsys package "$APP_PKG" 2>/dev/null | grep -E "READ_MEDIA|MANAGE_EXTERNAL_STORAGE|READ_EXTERNAL_STORAGE|WRITE_EXTERNAL_STORAGE|ACCESS_MEDIA_LOCATION" | head -30
cmd appops get "$APP_PKG" 2>/dev/null | grep -E "READ_MEDIA|MANAGE_EXTERNAL|READ_EXTERNAL|LEGACY" | head -20
echo "-- URI permissions"
dumpsys activity uri-permissions 2>/dev/null | grep -F "$APP_PKG" | head -20
pids=$(pidof "$APP_PKG" 2>/dev/null)
echo "pids=${pids:-none}"
for p in $pids; do
    echo "-- pid=$p"
    tr "\0" " " < "/proc/$p/cmdline" 2>/dev/null
    echo
    grep -E "^(Uid|Gid|VmRSS|VmSize):" "/proc/$p/status" 2>/dev/null
    echo "-- mountinfo（/storage、/mnt/user、/mnt/media_rw、Android/data|media|obb）"
    grep -E " /storage| /mnt/user| /mnt/media_rw|Android/(data|media|obb)" "/proc/$p/mountinfo" 2>/dev/null | head -80
    echo "-- logcat pid=$p（最后 150 行）"
    if logcat -d --pid=$p -t 200 >/dev/null 2>&1; then
        logcat -d --pid=$p -t 200 2>/dev/null | tail -150
    else
        logcat -d -t 3000 2>/dev/null | grep -F "$APP_PKG" | tail -150
    fi
done
echo "-- SI 规则（si-config.awk；P=启用，D=允许目录，U=未知模板）"
if [ ! -f "$CONF" ]; then
    echo "config missing: $CONF"
elif [ ! -f "$MOD/scripts/si-config.awk" ]; then
    echo "si-config.awk missing: $MOD/scripts/si-config.awk"
else
    awk -f "$MOD/scripts/si-config.awk" "$CONF" 2>/dev/null | awk -F"|" -v p="$APP_PKG" -v sp="shared-$APP_PKG" "\$2==p || \$2==sp"
fi
echo "-- configuration.json 是否包含该包（只报 true/false）"
if [ -f "$CONF" ]; then
    if grep -qF "\"$APP_PKG\"" "$CONF" 2>/dev/null; then
        echo "config_contains_pkg=true"
    else
        echo "config_contains_pkg=false"
    fi
else
    echo "config_contains_pkg=unknown(config missing)"
fi
'
fi

if [ -n "$TARGET_PATH" ]; then
runs "路径事实：$TARGET_PATH" '
echo "path=$TARGET_PATH"
ls -ld "$TARGET_PATH" 2>/dev/null
readlink -f "$TARGET_PATH" 2>/dev/null
stat -c "dev=%d inode=%i size=%s mtime=%y" "$TARGET_PATH" 2>/dev/null
df -h "$TARGET_PATH" 2>/dev/null
echo "-- mount（storage/media_rw/mnt/user）"
mount 2>/dev/null | grep -E "storage|media_rw|mnt/user" | head -40
case "$TARGET_PATH" in
    /sdcard|/sdcard/*) echo "path_class=internal-emulated(alias:sdcard)";;
    /storage/self/primary|/storage/self/primary/*) echo "path_class=internal-emulated(alias:self-primary)";;
    /storage/emulated/*) echo "path_class=internal-emulated";;
    /mnt/user/*) echo "path_class=mnt-user";;
    /data/media/*) echo "path_class=data-media";;
    /mnt/runtime/*) echo "path_class=runtime-alias";;
    /mnt/media_rw/*) echo "path_class=external-media_rw";;
    /storage/*) echo "path_class=external-volume(uuid?)";;
    *) echo "path_class=other";;
esac
case "$TARGET_PATH" in
    /sdcard/*) echo "canonical_hint=/storage/emulated/0/${TARGET_PATH#/sdcard/}";;
    /storage/self/primary/*) echo "canonical_hint=/storage/emulated/0/${TARGET_PATH#/storage/self/primary/}";;
    /data/media/0/*) echo "canonical_hint=/storage/emulated/0/${TARGET_PATH#/data/media/0/}";;
    /mnt/user/0/emulated/0/*) echo "canonical_hint=/storage/emulated/0/${TARGET_PATH#/mnt/user/0/emulated/0/}";;
esac
'
fi

runs "SI 配置目录" '
ls -la /data/adb/storage-isolation 2>/dev/null | head -30
echo
ls -lZ "$CONF" /data/adb/storage-isolation 2>/dev/null | head -20
'

runs "configuration.json" '
if [ -f "$CONF" ]; then
    echo "-- size"
    wc -c "$CONF" 2>/dev/null
    echo "-- last byte"
    if command -v od >/dev/null 2>&1; then
        tail -c 1 "$CONF" 2>/dev/null | od -An -c
    elif command -v hexdump >/dev/null 2>&1; then
        tail -c 1 "$CONF" 2>/dev/null | hexdump -C
    else
        tail -c 1 "$CONF" 2>/dev/null
        echo
    fi
    echo "-- sha256"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$CONF" 2>/dev/null
    elif command -v busybox >/dev/null 2>&1; then
        busybox sha256sum "$CONF" 2>/dev/null
    else
        echo "sha256sum unavailable"
    fi
else
    echo "MISSING: $CONF"
fi
'

runs "configuration keys（只字段名，不含值）" '
grep -o "\"[A-Za-z_]*\"[[:space:]]*:" "$CONF" 2>/dev/null | sort -u | head -60
'

runs "SI 配置字段/observers" '
echo "-- schema/server"
grep -o "\"version\"[[:space:]]*:[[:space:]]*[0-9]*" "$CONF" 2>/dev/null | head -5
cat /data/adb/storage-isolation/.server_version 2>/dev/null
echo "-- 字段出现次数"
for k in observers mount_dirs custom_dirs default_target accessibleFolders; do
    n=$(grep -c "\"$k\"" "$CONF" 2>/dev/null)
    [ -n "$n" ] || n=0
    echo "$k=$n"
done
echo "-- SI/ModulePackageConfig 日志"
logcat -d -v threadtime -b all 2>/dev/null | grep -iE "ModulePackageConfig|accessibleFolders|mount_dirs|observers" | tail -100
'

if [ "$FULL_CONFIG" = 1 ]; then
    runs "configuration.json 原文（含包名，慎发）" 'cat "$CONF" 2>/dev/null'
fi

runs "模块 config.conf" 'cat "$DATA/config.conf" 2>/dev/null'

runs "status.json" 'cat "$DATA/status.json" 2>/dev/null'

runs "daemon.log 最后 200 行" 'tail -n 200 "$DATA/daemon.log" 2>/dev/null'

runs "pid / lock / 数据目录" '
echo "supervisor: $(cat "$DATA/.supervisor.pid" 2>/dev/null)"
echo "daemon: $(cat "$DATA/.daemon.lock/pid" 2>/dev/null)"
for f in .supervisor.pid .daemon.lock/pid; do
    p=$(cat "$DATA/$f" 2>/dev/null)
    [ -n "$p" ] || continue
    echo "-- $f pid=$p"
    if [ -d "/proc/$p" ]; then
        tr "\0" " " < "/proc/$p/cmdline" 2>/dev/null
        echo
    else
        echo "pid not alive"
    fi
done
echo
ls -la "$DATA" 2>/dev/null | head -40
echo "-- lock dir"
ls -la "$DATA/.daemon.lock" 2>/dev/null
echo "-- last_mode / boot logs"
cat "$DATA/.last_mode" 2>/dev/null
echo
for f in boot-guard.log l3-boot.log; do
    [ -f "$DATA/$f" ] && { echo "== $f"; tail -n 80 "$DATA/$f" 2>/dev/null; }
done
echo "-- status/snapshot 时间"
stat -c "%n %y %s" "$DATA/status.json" "$MOD/webroot/snapshot.js" 2>/dev/null
echo "-- daemon.log.1"
tail -n 80 "$DATA/daemon.log.1" 2>/dev/null
echo "-- boot_id / CE"
echo "boot_id=$BOOT_ID"
getprop sys.user.0.ce_available 2>/dev/null
getprop vold.decrypt 2>/dev/null
dumpsys user 2>/dev/null | head -20
'

runs "启动链日志（service.sh/supervisor/eventd）" '
echo "-- logcat 缓冲/最旧可见行（count=0 可能是被滚掉）"
logcat -g -b all 2>/dev/null
logcat -d -b all 2>/dev/null | head -3
echo "-- 启动链"
logcat -d -v threadtime -b all 2>/dev/null | grep -iE "service.sh start|daemon launch failed|si-mount-fix|supervisor|si-mount-eventd|launch_failed" | tail -200
echo "-- 是否看到 service.sh start"
c=$(logcat -d -v threadtime -b all 2>/dev/null | grep -c "service.sh start")
echo "service.sh start count=$c"
echo "-- KSU/Magisk/Zygisk"
logcat -d -v threadtime -b all 2>/dev/null | grep -iE "ksud|kernelsu|magisk|zygisk" | tail -100
'

runs "开机状态" '
echo "boot_completed=$(getprop sys.boot_completed 2>/dev/null)"
echo "uptime=$(uptime 2>/dev/null)"
echo "date=$(date "+%Y-%m-%d %H:%M:%S %z" 2>/dev/null)"
cat /proc/uptime 2>/dev/null
'

runs "snapshot 快照" '
head -c 600 "$MOD/webroot/snapshot.js" 2>/dev/null
echo
'

runs "相关进程" '
ps -A -o pid,ppid,etime,args 2>/dev/null | grep -E "si-mount|supervisor|server-v355|zn-zygisk|providers.media|providers.downloads|media.module|redirectstorage" | grep -v -E "grep|sh -c|bash -c|si-diag"
'

runs "只读体检（fix -n）" '
if command -v timeout >/dev/null 2>&1; then
    timeout 45 sh "$MOD/scripts/fix-si-mounts.sh" -n -v 2>&1 | tail -n 40
else
    sh "$MOD/scripts/fix-si-mounts.sh" -n -v 2>&1 | tail -n 40
fi
'

runs "guard 开关" '
echo "persist.si_mount_fix.provider_guard=$(getprop persist.si_mount_fix.provider_guard 2>/dev/null)"
getprop 2>/dev/null | grep -i provider_guard
echo "注意：property 在 MediaProvider 进程内缓存，改完必须 kill/重启 MediaProvider 才生效。"
'

runs "SRHook 全量抓取" '
logcat -d -v threadtime -s SRHook:V 2>/dev/null > "$SRHOOK_FILE"
c=$(wc -l < "$SRHOOK_FILE" 2>/dev/null | tr -d " ")
echo "saved=$SRHOOK_FILE lines=${c:-0}"
echo "-- 最后 300 行"
tail -n 300 "$SRHOOK_FILE" 2>/dev/null
'

runs "SRHook 分类计数" '
if [ -f "$SRHOOK_FILE" ]; then
    for pat in "verdict=0" "verdict=1" "own=1" "allow=1" "cfg=null" "pre=0" "pre=1" "pre=-1" "would deny" "would close fd" "denied" "fd rejected" "open outside allowed scope" "fd outside allowed scope" "update denied" "would filter query volume" "would filter delete volume" "would reject applyBatch" "openFile" "openAssetFile" "openTypedAssetFile"; do
        n=$(grep -cF "$pat" "$SRHOOK_FILE" 2>/dev/null)
        [ -n "$n" ] || n=0
        printf "%-34s %s\n" "$pat" "$n"
    done
    echo "总行数：$(wc -l < "$SRHOOK_FILE" 2>/dev/null | tr -d " ")"
    echo "r.c transaction set: $(grep -F "r.c transaction code set size" "$SRHOOK_FILE" 2>/dev/null | tail -1)"
    echo "-- uid 分布（前 10）"
    grep -o "uid=[0-9]*" "$SRHOOK_FILE" 2>/dev/null | sort | uniq -c | sort -nr | head -10
    echo "-- query volume 值（前 10）"
    grep -o "would filter query volume=[^ ]*" "$SRHOOK_FILE" 2>/dev/null | sort | uniq -c | sort -nr | head -10
    echo "-- 实际拒绝/失败行（最后 30）"
    grep -E "outside allowed scope|update denied|denied uid=|fd rejected" "$SRHOOK_FILE" 2>/dev/null | tail -30
    echo "-- fd path 采样（最后 50）"
    grep -E "fd path=" "$SRHOOK_FILE" 2>/dev/null | tail -50
else
    echo "SRHook file missing"
fi
if [ -n "$APP_UID" ]; then
    echo "-- 目标 App uid=$APP_UID 的 SRHook 行"
    echo "target_uid_lines=$(grep -cF "uid=$APP_UID" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    grep -F "uid=$APP_UID" "$SRHOOK_FILE" 2>/dev/null | tail -40
fi
'

runs "SRMediaProvider 安装/日志" '
logcat -d -v threadtime -s SRMediaProvider:V 2>/dev/null > "$SRMEDIA_FILE"
echo "saved=$SRMEDIA_FILE lines=$(wc -l < "$SRMEDIA_FILE" 2>/dev/null | tr -d " ")"
echo "-- 最后 120 行"
tail -n 120 "$SRMEDIA_FILE" 2>/dev/null
echo "-- install/getService/publish/transaction"
grep -iE "install|getService|publishContentProvider|transaction code|media" "$SRMEDIA_FILE" 2>/dev/null | tail -100
'

MP_PIDS=$(mp_pids)
export MP_PIDS
runs "dex 是否加载 / Zygisk" '
echo "-- 本模块 pending/backup"
[ -f "$DATA/patch-pending-reboot" ] && echo "pending_reboot=$(cat "$DATA/patch-pending-reboot" 2>/dev/null)"
ls -la "$DATA/patch-backup" 2>/dev/null | head -10
echo "-- main.dex mtime"
stat -c "%n %y %s" "$ZMOD/main.dex" 2>/dev/null
echo "-- si-patch check 关键行"
sh "$MOD/scripts/si-patch.sh" check 2>/dev/null | grep -E "^(STATE|SDK|SI_VERSION|SI_VERSION_CODE|SI_MATCH|BACKUP_OK|PENDING_REBOOT)="
echo "-- MediaProvider maps（main.dex/rikka/storage-isolation）"
for p in $MP_PIDS; do
    echo "pid=$p"
    grep -E "main\.dex|rikka|storage-isolation" "/proc/$p/maps" 2>/dev/null | head -10
    echo "starttime=$(awk "{print \$22}" "/proc/$p/stat" 2>/dev/null)"
done
echo "-- Zygisk / StorageIsolation 日志"
logcat -d -v threadtime -b all 2>/dev/null | grep -iE "zygisk|storage.isolation|main\.dex|rikka" | tail -120
'

runs "MediaProvider 进程" '
mp="$MP_PIDS"
if [ -z "$mp" ]; then
    for k in com.android.providers.media.module com.google.android.providers.media.module com.android.providers.media com.samsung.android.providers.media; do
        p=$(pidof "$k" 2>/dev/null)
        [ -n "$p" ] && mp="$mp $p"
    done
fi
echo "media.provider pids=${mp:-none}"
for p in $mp; do
    ps -p "$p" -o pid,ppid,etime,args 2>/dev/null
    grep -E "^(Uid|VmRSS|VmSize):" "/proc/$p/status" 2>/dev/null
    echo "oom_score_adj=$(cat "/proc/$p/oom_score_adj" 2>/dev/null)"
    echo "-- maps（main.dex/rikka/storage-isolation）"
    grep -E "main\.dex|rikka|storage-isolation" "/proc/$p/maps" 2>/dev/null | head -10
    echo "-- mountinfo（/storage、/mnt/user、/mnt/media_rw、fuse）"
    grep -E " /storage| /mnt/user| /mnt/media_rw|fuse" "/proc/$p/mountinfo" 2>/dev/null | head -40
    echo "-- fd 采样（/storage、/mnt/user、/mnt/media_rw）"
    ls -l "/proc/$p/fd" 2>/dev/null | grep -E "/storage|/mnt/user|/mnt/media_rw" | head -20
    echo "-- MediaProvider lower-FS/FUSE 日志"
    logcat -d -v threadtime -s MediaProvider:V 2>/dev/null | grep -iE "lower FS|FUSE|Missing path|Mutation of _data" | tail -80
    tr "\0" " " < "/proc/$p/cmdline" 2>/dev/null
    echo
done
ps -A -o pid,ppid,etime,args 2>/dev/null | grep -E "providers.media|server-v355|redirectstorage|si-mount|zn-zygisk" | grep -v -E "grep|sh -c|bash -c|si-diag"
'

runs "近期错误 / 崩溃" '
logcat -d -b crash -t 80 2>/dev/null
echo "--"
logcat -d -v threadtime -t 4000 2>/dev/null | grep -iE "FATAL EXCEPTION|ANR in|SecurityException|SI provider guard|StorageIsolation|si-mount-fix" | tail -n 200
'

runs "dmesg 相关" '
dmesg 2>/dev/null | grep -iE "avc|si-mount|media|zygisk|lowmemory|kill" | tail -n 150
'

runs "日志量" '
echo "daemon.log lines=$(wc -l < "$DATA/daemon.log" 2>/dev/null | tr -d " ")"
echo "main logcat lines=$(logcat -d -b main 2>/dev/null | wc -l | tr -d " ")"
echo "all logcat lines=$(logcat -d -b all 2>/dev/null | wc -l | tr -d " ")"
'

runs "CPU / 负载" '
cat /proc/loadavg
echo
uptime
echo
dumpsys cpuinfo 2>/dev/null | head -60
'

runs "top" '
if top -b -n 1 >/dev/null 2>&1; then
    top -b -n 1 2>/dev/null | head -40
else
    top -n 1 2>/dev/null | head -40
fi
'

runs "发热相关进程（top 过滤）" '
if top -b -n 1 >/dev/null 2>&1; then
    top -b -n 1 2>/dev/null | grep -E "providers.media|providers.downloads|media.module|server-v355|redirectstorage|si-mount|zn-zygisk|system_server" | grep -v -E "grep|sh -c|bash -c|si-diag" | head -20
else
    top -n 1 2>/dev/null | grep -E "providers.media|providers.downloads|media.module|server-v355|redirectstorage|si-mount|zn-zygisk|system_server" | grep -v -E "grep|sh -c|bash -c|si-diag" | head -20
fi
'

runs "电池 / 温度" '
dumpsys battery 2>/dev/null | grep -E "level|temperature|status|health"
echo "-- thermalservice"
dumpsys thermalservice 2>/dev/null | grep -iE "Temperature|Status|Thermal" | head -30
echo "-- thermal zones"
for z in /sys/class/thermal/thermal_zone*; do
    [ -e "$z/temp" ] || continue
    printf "%s %s %s\n" "$z" "$(cat "$z/type" 2>/dev/null)" "$(cat "$z/temp" 2>/dev/null)"
done | head -40
'

runs "存储空间" '
df -h /data /storage/emulated/0 2>/dev/null
echo
du -sh "$DATA" 2>/dev/null
'

runs "存储卷/UUID" '
echo "-- sm volumes"
sm list-volumes all 2>/dev/null
sm get-primary-storage-uuid 2>/dev/null
echo "-- /storage"
ls -l /storage 2>/dev/null
readlink -f /storage/self/primary 2>/dev/null
echo "-- mounts"
mount 2>/dev/null | grep -E "media_rw|mnt/user| /storage" | head -60
for d in /storage/*; do
    [ -d "$d" ] || continue
    echo "## $d"
    df -h "$d" 2>/dev/null
    stat -f "$d" 2>/dev/null
done
echo "-- content query 路径形态（shell 视角，不是目标 App）"
content query --uri content://media/external_primary/file --projection _id,_data,relative_path,volume_name 2>/dev/null | head -20
'

runs "SELinux 文件标签" '
ls -lZ "$DATA" /data/adb/modules/si-mount-fix /data/adb/modules/zygisk-storage-isolation 2>/dev/null | head -40
'

runs "Magisk/KSU 模块列表" '
ls -la /data/adb/modules 2>/dev/null | head -40
'

MP_PIDS=$(mp_pids)
export MP_PIDS
runs "关键摘要（可直接截图）" '
echo "tag=${TAG:-none} app=${APP_PKG:-none} app_uid=${APP_UID:-none} path=${TARGET_PATH:-none}"
echo "boot_id=$BOOT_ID"
echo "Android=$(getprop ro.build.version.release 2>/dev/null) SDK=$(getprop ro.build.version.sdk 2>/dev/null) security_patch=$(getprop ro.build.version.security_patch 2>/dev/null)"
echo "模块版本：$(sed -n "s/^version=//p" "$MOD/module.prop" 2>/dev/null)"
echo "增强模块：$(grep -E "^version=" "$ZMOD/module.prop" 2>/dev/null | head -1)"
if [ -f "$ZMOD/main.dex" ]; then
    echo "main.dex：$(wc -c < "$ZMOD/main.dex" | tr -d " ") bytes mtime=$(stat -c "%y" "$ZMOD/main.dex" 2>/dev/null)"
else
    echo "main.dex：MISSING"
fi
_pc=$(sh "$MOD/scripts/si-patch.sh" check 2>/dev/null)
for _k in STATE SI_MATCH BACKUP_OK PENDING_REBOOT SI_VERSION SI_VERSION_CODE; do
    _v=$(printf '%s' "$_pc" | sed -n "s/^$_k=//p" | head -1)
    echo "$_k=${_v:-?}"
done
[ -f "$DATA/patch-pending-reboot" ] && echo "pending_reboot_file=$(cat "$DATA/patch-pending-reboot" 2>/dev/null)"
echo "SI App：$(dumpsys package "$SIAPP" 2>/dev/null | sed -n "s/.*versionName=//p" | head -1)"
if [ -f "$CONF" ]; then
    echo "configuration.json：$(wc -c < "$CONF" | tr -d " ") bytes"
else
    echo "configuration.json：MISSING"
fi
if [ -f "$DATA/status.json" ]; then
    _m=$(sed -n "s/.*\"mode\":\"\([^\"]*\)\".*/\1/p" "$DATA/status.json" 2>/dev/null | head -1)
    _r=$(sed -n "s/.*\"reason\":\"\([^\"]*\)\".*/\1/p" "$DATA/status.json" 2>/dev/null | head -1)
    _p=$(sed -n "s/.*\"pid\":\([0-9]*\).*/\1/p" "$DATA/status.json" 2>/dev/null | head -1)
    echo "status：mode=${_m:-?} reason=${_r:-?} pid=${_p:-?}"
fi
echo "service.sh start count=$(logcat -d -v threadtime -b all 2>/dev/null | grep -c "service.sh start")"
echo "guard：$(getprop persist.si_mount_fix.provider_guard 2>/dev/null)"
if [ -f "$SRHOOK_FILE" ]; then
    echo "SRHook 行数：$(wc -l < "$SRHOOK_FILE" 2>/dev/null | tr -d " ")"
    echo "SRHook would deny=$(grep -cF "would deny" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook denied=$(grep -cF "denied" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook fd rejected=$(grep -cF "fd rejected" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook verdict_0=$(grep -cF "verdict=0" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook verdict_1=$(grep -cF "verdict=1" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook own_1=$(grep -cF "own=1" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook allow_1=$(grep -cF "allow=1" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook cfg_null=$(grep -cF "cfg=null" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook query-filter=$(grep -cF "would filter query volume" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook delete-filter=$(grep -cF "would filter delete volume" "$SRHOOK_FILE" 2>/dev/null | head -1)"
    echo "SRHook applyBatch=$(grep -cF "would reject applyBatch" "$SRHOOK_FILE" 2>/dev/null | head -1)"
else
    echo "SRHook file missing"
fi
echo "MediaProvider pids=${MP_PIDS:-none}"
echo "-- top（相关进程）"
if top -b -n 1 >/dev/null 2>&1; then
    top -b -n 1 2>/dev/null | grep -E "providers.media|providers.downloads|media.module|server-v355|redirectstorage|si-mount|zn-zygisk|system_server" | grep -v -E "grep|sh -c|bash -c|si-diag" | head -8
else
    top -n 1 2>/dev/null | grep -E "providers.media|providers.downloads|media.module|server-v355|redirectstorage|si-mount|zn-zygisk|system_server" | grep -v -E "grep|sh -c|bash -c|si-diag" | head -8
fi
'

sec "完成"
say "报告已打印并保存：$REPORT"
say "SRHook 全量：$SRHOOK_FILE"
say "SRMediaProvider：$SRMEDIA_FILE"
if [ "$FULL_CONFIG" = 1 ]; then
    say "提醒：本次包含 configuration.json 原文（含包名/路径），只私下发作者。"
fi
if [ -n "$APP_PKG" ] || [ -n "$TARGET_PATH" ]; then
    say "提醒：本次包含 App 包名/路径/日志，只私下发作者。"
fi
say "请把上面的完整终端输出（或 report.txt）连同复现步骤发回。"
if [ -n "$GUARD_MODE" ]; then
    say "提醒：guard 当前是 $GUARD_MODE，测完执行 --guard-mode 1 恢复。"
fi
if [ -n "$TAG" ]; then
    say "提醒：before/after 必须同一个 boot_id 才可对比；本次 boot_id=$BOOT_ID。"
fi

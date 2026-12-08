#!/system/bin/sh
# si-patch.sh — SI 兼容性检测：Android 15/16/17 通用 main.dex 注入。
#
# 只替换 zygisk-storage-isolation 模块的 main.dex：
#   /data/adb/modules/zygisk-storage-isolation/main.dex
#   原版 90,740 B / sha256 a407674bba778267bac3d50bbdf528fa72fc219f46ef0463ad91bc58a56e82b9
#   当前通用 101,488 B / sha256 5e45e38d9f847256ea505806ea5e4f2f920cba4551dec2ab74164266960d8ff9
#     （当前版本，A15/A16/A17 通用）
#   可升级旧链 101,308 B / sha256 791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1
#     （上一已发布通用 dex，识别为 patched-legacy，可原地升级）
#   历史 v2.1 92,856 B / 2f3ca326...；中间版 99,804 B / f7ffc4b5...
#   旧版 88,336 B / sha256 5413a01b6c49f360f3851af60be8820fcb8a4595d0c15697fcebac88b6d73891
# 通用 main.dex 自包含、不联网，按系统能力探测；A15/A16/A17 使用同一 dex。
# main.dex 由 Zygisk 模块在开机时加载，替换后跨重启保持；只写文件，不重启 SI server。
# 兼容性检测资产随模块 assets/main.dex 分发，不要修改内容。
# 适用模块与文件名取自 module.prop 的 siPatchModule / siPatchTarget，版本取自
# siPatchVersion / siPatchVersionCode；脚本里不写版本字面量。
#
# 用法：sh si-patch.sh check|status|apply|restore [--force]
#   check          输出 KEY=VALUE；只读文件哈希/大小，不扫 /proc、不清理任何标记
#   status         给人看的一行状态（含 Android 版本与已恢复能力摘要；只读）
#   apply          仅 SDK=35/36/37、zygisk 模块适用、目标为原版/旧版时执行；先备份、再校验、失败回滚
#   restore        当前为通用版/旧版时，从新到旧找第一份 sha==原版的备份恢复
#   restore --force 当前不是已知版本（如 unknown）但存在有效原版备份时，显式覆盖恢复
#
# 实验性（灰度，默认不启用）：sh si-patch.sh so check|apply|restore [--force]
#   so check       输出 SO_STATE/ABI 明细，只读
#   so apply       对当前适配版本的 4 个 ABI .so 各改 1 个字节：companion 握手读
#                  失败时不再无限重试（修 zn-zygisk-companion 高 CPU）。原地写、先备份。
#   so restore     反写原字节还原（保持同一 inode）
#   so restore --force 当前为 unknown 但 .sieof-orig 有效时，用备份整份恢复
#   注意：Zygisk Next 1.4+ 已不再触发该路径，本项属预防性修复；不改 main.dex。
#
# 只碰 zygisk-storage-isolation/main.dex（so 子命令是另一条路径，只改 zygisk/*.so）：
# 不改 SI 配置、不动 SI 的其它文件；apply/restore 成功只提示重启生效。
# so 子命令会额外杀 companion 让它重新加载（ZN 下次请求自动重建）。
LC_ALL=C
export LC_ALL

ORIGINAL_SHA=a407674bba778267bac3d50bbdf528fa72fc219f46ef0463ad91bc58a56e82b9
ORIGINAL_SIZE=90740
PATCH_SHA=5e45e38d9f847256ea505806ea5e4f2f920cba4551dec2ab74164266960d8ff9
PATCH_SIZE=101488
# 历史兼容补丁：上一通用版、中间版。可识别、可升级。
PREV_PATCH_SHA_21=2f3ca3263225d2577ab132e16dcc7273a61a80feea232b2f32e0100f6b3c8a22
PREV_PATCH_SIZE_21=92856
PREV_PATCH_SHA_MID=f7ffc4b53386a48ab48f8356569d27d88c8b41022389e180eb4a1e789fbf8258
PREV_PATCH_SIZE_MID=99804
# 上一正式版通用 dex 链：必须识别为 patched-legacy，可原地升级。
PREV_PATCH_SHA_V22=5e342a662f9e553ee7ce4dd666cac3de46b2cb08f86d25d0f768e7df7e8d4b51
PREV_PATCH_SIZE_V22=99840
PREV_PATCH_SHA_V222=55703d620c3deab81122651289ce77730aebda9464a75d501df0069f044d108c
PREV_PATCH_SIZE_V222=100172
# 上一已发布通用 dex：必须识别并原地升级。
PREV_PATCH_SHA_V223=791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1
PREV_PATCH_SIZE_V223=101308
# 旧版自建补丁：可识别、可原地升级到通用版；无原版备份时无法恢复原版。
LEGACY_PATCH_SHA=5413a01b6c49f360f3851af60be8820fcb8a4595d0c15697fcebac88b6d73891
LEGACY_PATCH_SIZE=88336

case "$0" in */*) D=${0%/*} ;; *) D=. ;; esac
MODDIR=${SI_MOD:-$D/..}
DATA=${SI_DATA:-/data/adb/si-mount-fix}
PROP=$MODDIR/module.prop
CP=cp
CHOWN=chown

# 适用模块/文件名/版本只来自 module.prop；缺失时用已知目标兜底，apply 会因版本门禁拒绝。
PATCH_FOR_MODULE=
PATCH_FOR_TARGET=
PATCH_FOR_VERSION=
PATCH_FOR_VERSION_CODE=
if [ -r "$PROP" ]; then
  PATCH_FOR_MODULE=$(sed -n 's/^siPatchModule=//p' "$PROP" 2>/dev/null | head -1)
  PATCH_FOR_TARGET=$(sed -n 's/^siPatchTarget=//p' "$PROP" 2>/dev/null | head -1)
  PATCH_FOR_VERSION=$(sed -n 's/^siPatchVersion=//p' "$PROP" 2>/dev/null | head -1)
  PATCH_FOR_VERSION_CODE=$(sed -n 's/^siPatchVersionCode=//p' "$PROP" 2>/dev/null | head -1)
fi
[ -n "$PATCH_FOR_MODULE" ] || PATCH_FOR_MODULE=zygisk-storage-isolation
[ -n "$PATCH_FOR_TARGET" ] || PATCH_FOR_TARGET=main.dex
TARGET=$PATCH_FOR_TARGET
TARGET_DIR=/data/adb/modules/$PATCH_FOR_MODULE
MODULE_PROP=$TARGET_DIR/module.prop
ASSET=$MODDIR/assets/$TARGET

# 测试钩子只在 SI_TEST=1 时生效，生产环境忽略残留变量。
# ORIGINAL_SHA/SIZE 可换成小样本扮演“原版”；补丁哈希/大小始终用真实值。
if [ "$SI_TEST" = 1 ]; then
  [ -n "${SI_PATCH_DATA:-}" ] && DATA=$SI_PATCH_DATA
  [ -n "${SI_PATCH_TARGET_DIR:-}" ] && TARGET_DIR=$SI_PATCH_TARGET_DIR
  [ -n "${SI_PATCH_ASSET:-}" ] && ASSET=$SI_PATCH_ASSET
  [ -n "${SI_PATCH_ORIGINAL_SHA:-}" ] && ORIGINAL_SHA=$SI_PATCH_ORIGINAL_SHA
  [ -n "${SI_PATCH_ORIGINAL_SIZE:-}" ] && ORIGINAL_SIZE=$SI_PATCH_ORIGINAL_SIZE
  [ -n "${SI_PATCH_LEGACY_SHA:-}" ] && LEGACY_PATCH_SHA=$SI_PATCH_LEGACY_SHA
  [ -n "${SI_PATCH_LEGACY_SIZE:-}" ] && LEGACY_PATCH_SIZE=$SI_PATCH_LEGACY_SIZE
  # 历史链身份也允许测试覆盖：仅供 patch.test 构造 patched-legacy 旧链，不改变默认行为。
  [ -n "${SI_PATCH_PREV22_SHA:-}" ] && PREV_PATCH_SHA_V22=$SI_PATCH_PREV22_SHA
  [ -n "${SI_PATCH_PREV22_SIZE:-}" ] && PREV_PATCH_SIZE_V22=$SI_PATCH_PREV22_SIZE
  [ -n "${SI_PATCH_PREV222_SHA:-}" ] && PREV_PATCH_SHA_V222=$SI_PATCH_PREV222_SHA
  [ -n "${SI_PATCH_PREV222_SIZE:-}" ] && PREV_PATCH_SIZE_V222=$SI_PATCH_PREV222_SIZE
  [ -n "${SI_PATCH_PREV223_SHA:-}" ] && PREV_PATCH_SHA_V223=$SI_PATCH_PREV223_SHA
  [ -n "${SI_PATCH_PREV223_SIZE:-}" ] && PREV_PATCH_SIZE_V223=$SI_PATCH_PREV223_SIZE
  [ -n "${SI_PATCH_CP:-}" ] && CP=$SI_PATCH_CP
  [ -n "${SI_PATCH_CHOWN:-}" ] && CHOWN=$SI_PATCH_CHOWN
fi
# collect_state 的“基础旧版”身份：默认常量，或 SI_TEST=1 时由上面的钩子换成的样本。
# 每次 collect_state 都从这两个基础值重新开始，历史链分支只覆盖本次识别结果（C13）。
BASE_LEGACY_PATCH_SHA=$LEGACY_PATCH_SHA
BASE_LEGACY_PATCH_SIZE=$LEGACY_PATCH_SIZE
DEX=$TARGET_DIR/$TARGET
MODULE_PROP=$TARGET_DIR/module.prop
# 首次提示标记按目标文件+适用版本区分；旧版单一 .patch_prompted 不再命中。
PROMPT_TAG=$(printf '%s.%s' "$TARGET" "$PATCH_FOR_VERSION" | tr -c 'A-Za-z0-9._-' '_')
PROMPT_FILE=$DATA/.patch_prompted.$PROMPT_TAG
PENDING_FILE=$DATA/patch-pending-reboot
BACKUP_DIR=$DATA/patch-backup
LOCK=$DATA/.si-patch.lock

detect_sdk() {
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_PATCH_SDK:-}" ]; then
    printf '%s\n' "$SI_PATCH_SDK"
    return 0
  fi
  getprop ro.build.version.sdk 2>/dev/null | tr -d '[:space:]'
}

# Android 版本名只用于展示；能力文本按系统版本给出，不声称真机验证。
sdk_name() {
  case "$1" in
    35) printf 'Android 15' ;;
    36) printf 'Android 16' ;;
    37) printf 'Android 17' ;;
    *)  printf '未知' ;;
  esac
}

# check 的 CAPS：该版本由通用 dex 按系统能力探测到的恢复能力。
caps_text() {
  case "$1" in
    35) printf '%s' '应用列表兼容（旧 ParceledListSlice 路径）；MediaProvider 导出；applyBatch；DownloadProvider；ServiceManager 旧接口，可用时走 QPR Service union；A15 release 不会启用不存在的 getService2' ;;
    36) printf '%s' '应用列表兼容；MediaProvider 导出；applyBatch；DownloadProvider；getService2/checkService/checkService2（A16 形态）' ;;
    37) printf '%s' '应用列表恢复（PackageInfoList → List）；MediaProvider 导出；applyBatch；DownloadProvider；getService2/checkService2（checkService 为 IBinder）' ;;
    *)  printf '%s' '未知版本，不做能力探测' ;;
  esac
}

# 给人看的一行能力摘要（完整文本见 CAPS）。
caps_brief() {
  case "$1" in
    35) printf '%s' '应用列表兼容 · MediaProvider 导出 · applyBatch · DownloadProvider · ServiceManager 旧接口/QPR union' ;;
    36) printf '%s' '应用列表兼容 · MediaProvider 导出 · applyBatch · DownloadProvider · getService2/checkService2' ;;
    37) printf '%s' '应用列表恢复 · MediaProvider 导出 · applyBatch · DownloadProvider · getService2/checkService2' ;;
    *)  printf '%s' '未知' ;;
  esac
}

# 启动标识：优先 boot_id；没有时用当前时间减 /proc/uptime 秒数得到本次开机时刻。
# 只读这两个定点文件，不遍历 /proc。
current_boot_id() {
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_PATCH_BOOT_ID:-}" ]; then
    printf '%s\n' "$SI_PATCH_BOOT_ID"
    return 0
  fi
  _bid=
  if [ -r /proc/sys/kernel/random/boot_id ]; then
    _bid=$(sed -n '1p' /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '[:space:]')
  fi
  if [ -n "$_bid" ]; then
    printf 'id:%s\n' "$_bid"
    return 0
  fi
  _up=
  if [ -r /proc/uptime ]; then
    _up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
  fi
  _now=$(date +%s 2>/dev/null)
  case "$_up" in ''|*[!0-9]*) _up= ;; esac
  case "$_now" in ''|*[!0-9]*) _now= ;; esac
  if [ -n "$_up" ] && [ -n "$_now" ]; then
    printf 'uptime:%s\n' "$((_now - _up))"
    return 0
  fi
  return 1
}

mark_pending_reboot() {
  _bid=$(current_boot_id) || return 1
  [ -n "$_bid" ] || return 1
  mkdir -p "$DATA" 2>/dev/null || return 1
  ( umask 077; printf '%s\n' "$_bid" > "$PENDING_FILE" ) 2>/dev/null || return 1
  chmod 600 "$PENDING_FILE" 2>/dev/null
  return 0
}

clear_pending_reboot() {
  rm -f "$PENDING_FILE" 2>/dev/null
}

# 过期 pending 标记（写入后已经重启过）只在写路径（apply/restore）清理：
# check/status 是只读命令，不改变任何状态（N2：诊断/查看时不能顺手删标记）。
# 依赖调用前刚跑过一次 collect_state（PENDING_REBOOT 才是最新值）。
cleanup_stale_pending() {
  [ -f "$PENDING_FILE" ] || return 0
  [ "$PENDING_REBOOT" = 1 ] && return 0
  rm -f "$PENDING_FILE" 2>/dev/null
  PENDING_REBOOT=0
  return 0
}

sha256_of() {
  [ -f "$1" ] || return 1
  command -v sha256sum >/dev/null 2>&1 || return 1
  sha256sum "$1" 2>/dev/null | awk '{print $1}'
}

file_size() {
  wc -c < "$1" 2>/dev/null | tr -d '[:space:]'
}

target_version() {
  [ -r "$MODULE_PROP" ] || return 0
  sed -n 's/^version=//p' "$MODULE_PROP" 2>/dev/null | head -1
}

target_version_code() {
  [ -r "$MODULE_PROP" ] || return 0
  sed -n 's/^versionCode=//p' "$MODULE_PROP" 2>/dev/null | head -1
}

# 备份文件名是 main.dex.<YYYYmmdd-HHMMSS>[.<序号>]；临时文件以点开头，不会混进来。
list_backups() {
  [ -d "$BACKUP_DIR" ] || return 0
  for _b in "$BACKUP_DIR/$TARGET".*; do
    [ -f "$_b" ] || continue
    case "${_b##*/}" in
      *".tmp."*) continue ;;
    esac
    printf '%s\n' "$_b"
  done
}

count_backups() {
  list_backups | wc -l | tr -d '[:space:]'
}

# 从新到旧扫描，返回第一份 sha256 等于原版的备份；没有则输出空。
find_original_backup() {
  list_backups | sort -r | while IFS= read -r _b; do
    [ -n "$_b" ] || continue
    if [ "$(sha256_of "$_b")" = "$ORIGINAL_SHA" ]; then
      printf '%s\n' "$_b"
      break
    fi
  done
}

# 版本门禁：module.prop 有的字段必须匹配；版本信息完全读不到时，以目标文件存在作为适用范围依据。
version_ok() {
  [ -n "$PATCH_FOR_VERSION" ] || return 1
  if [ -n "$SI_VERSION" ]; then
    _v=${SI_VERSION#v}
    _tv=${PATCH_FOR_VERSION#v}
    [ "$_v" = "$_tv" ] || return 1
  fi
  if [ -n "$PATCH_FOR_VERSION_CODE" ] && [ -n "$SI_VERSION_CODE" ]; then
    [ "$SI_VERSION_CODE" = "$PATCH_FOR_VERSION_CODE" ] || return 1
  fi
  return 0
}

SDK=$(detect_sdk)
[ -n "$SDK" ] || SDK=unknown
SI_VERSION=
SI_VERSION_CODE=
SIZE=0
SHA=
MTIME=0
DEX_EXISTS=0
STATE=
SI_MATCH=0
BACKUP_COUNT=0
BACKUP_OK=0
PROMPTED=0
PENDING_REBOOT=0
FORCE=0
TMP_TARGET=
TMP_CUR=
BACKUP=
LEGACY_BACKUP=
LEGACY=0
LOCK_HELD=0

collect_state() {
  # C13：旧版身份每次从基础常量重新开始，避免上一次 collect 命中的历史链残留下来，
  # 让同一进程里的第二次检测把合法的旧版自建补丁误判为 unknown。
  # 历史链分支只覆盖本次识别结果；check 的输出键与单次调用语义保持不变。
  LEGACY_PATCH_SHA=$BASE_LEGACY_PATCH_SHA
  LEGACY_PATCH_SIZE=$BASE_LEGACY_PATCH_SIZE
  LEGACY=0
  SIZE=0
  SHA=
  MTIME=0
  DEX_EXISTS=0
  if [ -f "$DEX" ]; then
    DEX_EXISTS=1
    _size=$(file_size "$DEX")
    case "$_size" in
      ''|*[!0-9]*) SIZE=0 ;;
      *) SIZE=$_size ;;
    esac
    SHA=$(sha256_of "$DEX")
    _mtime=$(stat -c %Y "$DEX" 2>/dev/null)
    case "$_mtime" in
      ''|*[!0-9]*) MTIME=0 ;;
      *) MTIME=$_mtime ;;
    esac
  fi
  SI_VERSION=$(target_version)
  SI_VERSION_CODE=$(target_version_code)
  SI_MATCH=0
  if [ "$DEX_EXISTS" = 1 ] && version_ok; then SI_MATCH=1; fi
  BACKUP_COUNT=$(count_backups)
  BACKUP_OK=0
  if [ -n "$(find_original_backup)" ]; then BACKUP_OK=1; fi
  if [ -f "$PROMPT_FILE" ]; then PROMPTED=1; else PROMPTED=0; fi
  PENDING_REBOOT=0
  if [ -f "$PENDING_FILE" ]; then
    _cur_boot=$(current_boot_id)
    _pending_boot=$(sed -n '1p' "$PENDING_FILE" 2>/dev/null)
    if [ -n "$_cur_boot" ] && [ "$_pending_boot" = "$_cur_boot" ]; then
      PENDING_REBOOT=1
    fi
    # 已重启（启动标识变化）或读不到当前标识时只是“过期”，不在只读路径删除；
    # 由 apply/restore 通过 cleanup_stale_pending 清理（N2）。
  fi

  if [ "$SDK" != 35 ] && [ "$SDK" != 36 ] && [ "$SDK" != 37 ]; then
    STATE=unsupported
  elif [ "$DEX_EXISTS" != 1 ]; then
    STATE=no-target
  elif [ "$SHA" = "$ORIGINAL_SHA" ] && [ "$SIZE" = "$ORIGINAL_SIZE" ]; then
    STATE=original
  elif [ "$SHA" = "$PATCH_SHA" ] && [ "$SIZE" = "$PATCH_SIZE" ]; then
    STATE=patched
  elif [ "$SHA" = "$LEGACY_PATCH_SHA" ] && [ "$SIZE" = "$LEGACY_PATCH_SIZE" ]; then
    STATE=patched-legacy
    LEGACY=1
  elif [ "$SHA" = "$PREV_PATCH_SHA_V22" ] && [ "$SIZE" = "$PREV_PATCH_SIZE_V22" ]; then
    STATE=patched-legacy
    LEGACY=1
    LEGACY_PATCH_SHA=$SHA
    LEGACY_PATCH_SIZE=$SIZE
  elif [ "$SHA" = "$PREV_PATCH_SHA_V222" ] && [ "$SIZE" = "$PREV_PATCH_SIZE_V222" ]; then
    STATE=patched-legacy
    LEGACY=1
    LEGACY_PATCH_SHA=$SHA
    LEGACY_PATCH_SIZE=$SIZE
  elif [ "$SHA" = "$PREV_PATCH_SHA_V223" ] && [ "$SIZE" = "$PREV_PATCH_SIZE_V223" ]; then
    STATE=patched-legacy
    LEGACY=1
    LEGACY_PATCH_SHA=$SHA
    LEGACY_PATCH_SIZE=$SIZE
  elif [ "$SHA" = "$PREV_PATCH_SHA_21" ] && [ "$SIZE" = "$PREV_PATCH_SIZE_21" ]; then
    STATE=patched-legacy
    LEGACY=1
    LEGACY_PATCH_SHA=$SHA
    LEGACY_PATCH_SIZE=$SIZE
  elif [ "$SHA" = "$PREV_PATCH_SHA_MID" ] && [ "$SIZE" = "$PREV_PATCH_SIZE_MID" ]; then
    STATE=patched-legacy
    LEGACY=1
    LEGACY_PATCH_SHA=$SHA
    LEGACY_PATCH_SIZE=$SIZE
  else
    STATE=unknown
  fi
}

print_check() {
  printf 'STATE=%s\n' "$STATE"
  printf 'SDK=%s\n' "$SDK"
  printf 'SDK_NAME=%s\n' "$(sdk_name "$SDK")"
  printf 'CAPS=%s\n' "$(caps_text "$SDK")"
  printf 'SI_VERSION=%s\n' "${SI_VERSION:-}"
  printf 'SI_VERSION_CODE=%s\n' "${SI_VERSION_CODE:-}"
  printf 'SI_TARGET_MODULE=%s\n' "$PATCH_FOR_MODULE"
  printf 'SI_TARGET_VERSION=%s\n' "${PATCH_FOR_VERSION:-}"
  printf 'SI_TARGET_VERSION_CODE=%s\n' "${PATCH_FOR_VERSION_CODE:-}"
  printf 'SI_TARGET_FILE=%s\n' "$TARGET"
  printf 'SI_MATCH=%s\n' "$SI_MATCH"
  printf 'DEX=%s\n' "$DEX"
  printf 'SIZE=%s\n' "$SIZE"
  printf 'MTIME=%s\n' "$MTIME"
  printf 'SHA=%s\n' "${SHA:-}"
  printf 'ORIGINAL_SIZE=%s\n' "$ORIGINAL_SIZE"
  printf 'ORIGINAL_SHA=%s\n' "$ORIGINAL_SHA"
  printf 'PATCH_SIZE=%s\n' "$PATCH_SIZE"
  printf 'PATCH_SHA=%s\n' "$PATCH_SHA"
  printf 'LEGACY=%s\n' "$LEGACY"
  printf 'BACKUP_COUNT=%s\n' "$BACKUP_COUNT"
  printf 'BACKUP_OK=%s\n' "$BACKUP_OK"
  printf 'PROMPTED=%s\n' "$PROMPTED"
  printf 'PENDING_REBOOT=%s\n' "$PENDING_REBOOT"
}

# C14：patched-legacy 且无原版备份时的统一提示（status/restore 共用同一句，避免两处不一致）。
# 不再引导用户“先升级到通用版”来恢复原版：升级只会备份当前旧补丁，不会产生原版备份。
legacy_nobackup_hint() {
  printf '%s' '缺少原版备份，无法恢复原版；可升级到通用版继续使用（升级只备份当前旧补丁，不会产生原版备份），或从其它备份恢复、重装 zygisk-storage-isolation 原版模块'
}

status_line() {
  _sdk_name=$(sdk_name "$SDK")
  _caps=$(caps_brief "$SDK")
  case "$STATE" in
    original|patched|patched-legacy|unknown)
      if [ "$SI_MATCH" != 1 ]; then
        printf '兼容性检测：不适用（%s（SDK %s）· 当前 zygisk-storage-isolation %s，仅适用于 %s / %s）\n' \
          "$_sdk_name" "$SDK" "${SI_VERSION:-版本未知}" "${PATCH_FOR_VERSION:-未知版本}" "$TARGET"
        return 0
      fi ;;
  esac
  case "$STATE" in
    unsupported)
      printf '兼容性检测：不适用（%s（SDK %s），仅支持 Android 15/16/17（SDK 35/36/37））\n' \
        "$_sdk_name" "$SDK" ;;
    no-target)
      printf '兼容性检测：未检测到 zygisk-storage-isolation 的 %s（%s（SDK %s）· %s）\n' \
        "$TARGET" "$_sdk_name" "$SDK" "$DEX" ;;
    original)
      if [ "$SI_MATCH" = 1 ]; then
        printf '兼容性检测：可应用（%s（SDK %s）· zygisk-storage-isolation %s · 原版 %s · 能力：%s）\n' \
          "$_sdk_name" "$SDK" "${SI_VERSION:-版本未知}" "$TARGET" "$_caps"
      else
        printf '兼容性检测：不适用（%s（SDK %s）· 当前 zygisk-storage-isolation %s，仅适用于 %s / %s）\n' \
          "$_sdk_name" "$SDK" "${SI_VERSION:-版本未知}" "${PATCH_FOR_VERSION:-未知版本}" "$TARGET"
      fi ;;
    patched)
      if [ "$BACKUP_OK" = 1 ]; then
        printf '兼容性检测：已注入（%s（SDK %s）· zygisk-storage-isolation %s · 能力：%s；重启手机生效，可恢复原版）\n' \
          "$_sdk_name" "$SDK" "${SI_VERSION:-版本未知}" "$_caps"
      else
        printf '兼容性检测：已注入（%s（SDK %s）· zygisk-storage-isolation %s · 能力：%s；重启手机生效，没有可用的原版备份）\n' \
          "$_sdk_name" "$SDK" "${SI_VERSION:-版本未知}" "$_caps"
      fi ;;
    patched-legacy)
      if [ "$BACKUP_OK" = 1 ]; then
        printf '兼容性检测：旧版注入（%s（SDK %s）· 能力：%s；可升级到通用版，或恢复原版）\n' \
          "$_sdk_name" "$SDK" "$_caps"
      else
        printf '兼容性检测：旧版注入（%s（SDK %s）· 能力：%s；%s）\n' \
          "$_sdk_name" "$SDK" "$_caps" "$(legacy_nobackup_hint)"
      fi ;;
    *)
      if [ "$BACKUP_OK" = 1 ]; then
        printf '兼容性检测：版本/哈希不匹配，未动（%s（SDK %s）· 能力：%s；有可用的原版备份，可强制恢复）\n' \
          "$_sdk_name" "$SDK" "$_caps"
      else
        printf '兼容性检测：版本/哈希不匹配，未动（%s（SDK %s）· 能力：%s；没有可用的原版备份，无法恢复原版；sha256 %s）\n' \
          "$_sdk_name" "$SDK" "$_caps" "${SHA:-读取失败}"
      fi ;;
  esac
}

die() {
  printf 'si-patch: %s\n' "$1" >&2
  exit "${2:-1}"
}

log_action() {
  _ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
  [ -n "$_ts" ] || _ts=$(date +%s 2>/dev/null)
  printf '%s %s\n' "${_ts:-?}" "$*" >> "$DATA/patch.log" 2>/dev/null
  chmod 600 "$DATA/patch.log" 2>/dev/null
}

release_lock() {
  [ "$LOCK_HELD" = 1 ] || return 0
  if [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ]; then
    rm -rf "$LOCK" 2>/dev/null
  fi
  LOCK_HELD=0
}

cleanup() {
  if [ -n "$TMP_TARGET" ]; then rm -f "$TMP_TARGET" 2>/dev/null; fi
  if [ -n "$TMP_CUR" ]; then rm -f "$TMP_CUR" 2>/dev/null; fi
  release_lock
  return 0
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM HUP

acquire_lock() {
  mkdir -p "$DATA" 2>/dev/null || die "无法创建数据目录 $DATA" 3
  chmod 700 "$DATA" 2>/dev/null
  if ! mkdir "$LOCK" 2>/dev/null; then
    _lp=$(cat "$LOCK/pid" 2>/dev/null)
    if [ -z "$_lp" ]; then
      # 另一个进程刚 mkdir、还没写 pid：给 1 秒，别把活锁当陈旧锁抢掉。
      _i=0
      while [ "$_i" -lt 10 ]; do
        sleep 0.1 2>/dev/null || sleep 1
        _lp=$(cat "$LOCK/pid" 2>/dev/null)
        [ -n "$_lp" ] && break
        _i=$((_i + 1))
      done
    fi
    if [ -n "$_lp" ] && kill -0 "$_lp" 2>/dev/null; then
      die "另一个补丁操作正在进行（PID $_lp），请稍后再试" 4
    fi
    rm -rf "$LOCK" 2>/dev/null
    mkdir "$LOCK" 2>/dev/null || die "无法创建锁目录 $LOCK" 3
  fi
  chmod 700 "$LOCK" 2>/dev/null
  printf '%s\n' "$$" > "$LOCK/pid" 2>/dev/null || {
    rm -rf "$LOCK" 2>/dev/null
    die "无法写锁文件 $LOCK/pid" 3
  }
  chmod 600 "$LOCK/pid" 2>/dev/null
  LOCK_HELD=1
}

# 把 $1 复制到目标 dex：临时文件里 chown/chmod、校验 $2/$3，再原子替换。
install_file() {
  _src=$1
  _want=$2
  _want_size=$3
  _tmp=$TARGET_DIR/.$TARGET.new.$$
  TMP_TARGET=$_tmp
  if ! "$CP" "$_src" "$_tmp"; then
    rm -f "$_tmp" 2>/dev/null
    TMP_TARGET=
    return 1
  fi
  # 真机为 root；测试可用 SI_PATCH_CHOWN 注入可记录的命令，CI 非 root 也能覆盖这一步。
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_PATCH_CHOWN:-}" ]; then
    if ! "$CHOWN" root:root "$_tmp" 2>/dev/null; then
      rm -f "$_tmp" 2>/dev/null
      TMP_TARGET=
      return 1
    fi
  elif [ "$(id -u 2>/dev/null)" = 0 ]; then
    if ! "$CHOWN" root:root "$_tmp" 2>/dev/null; then
      rm -f "$_tmp" 2>/dev/null
      TMP_TARGET=
      return 1
    fi
  fi
  if ! chmod 644 "$_tmp" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    TMP_TARGET=
    return 1
  fi
  _got=$(sha256_of "$_tmp")
  _gsize=$(file_size "$_tmp")
  if [ "$_got" != "$_want" ] || [ "$_gsize" != "$_want_size" ]; then
    rm -f "$_tmp" 2>/dev/null
    TMP_TARGET=
    return 1
  fi
  if ! mv -f "$_tmp" "$DEX" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    TMP_TARGET=
    return 1
  fi
  TMP_TARGET=
  # 测试钩子：mv 之后故意写坏目标，验证最后一道 sha256 校验和回滚确实生效。
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_PATCH_CORRUPT_AFTER_MV:-}" ] \
     && [ ! -e "$SI_PATCH_CORRUPT_AFTER_MV" ]; then
    : > "$SI_PATCH_CORRUPT_AFTER_MV" 2>/dev/null
    printf 'si-patch test corruption\n' > "$DEX" 2>/dev/null
  fi
  _got=$(sha256_of "$DEX")
  _gsize=$(file_size "$DEX")
  [ "$_got" = "$_want" ] && [ "$_gsize" = "$_want_size" ]
}

create_backup() {
  mkdir -p "$BACKUP_DIR" 2>/dev/null || die "无法创建备份目录 $BACKUP_DIR" 5
  chmod 700 "$BACKUP_DIR" 2>/dev/null
  _ts=$(date '+%Y%m%d-%H%M%S' 2>/dev/null)
  [ -n "$_ts" ] || _ts=$(date +%s 2>/dev/null)
  _tmp=$BACKUP_DIR/.$TARGET.$_ts.tmp.$$
  BACKUP=$BACKUP_DIR/$TARGET.$_ts
  _n=0
  while [ -e "$BACKUP" ]; do
    _n=$((_n + 1))
    BACKUP=$BACKUP_DIR/$TARGET.$_ts.$(printf '%03d' "$_n")
  done
  if ! "$CP" "$DEX" "$_tmp"; then
    rm -f "$_tmp" 2>/dev/null
    die "备份原版 dex 失败" 5
  fi
  if ! chmod 600 "$_tmp" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    die "设置备份权限失败" 5
  fi
  _got=$(sha256_of "$_tmp")
  _gsize=$(file_size "$_tmp")
  if [ "$_got" != "$ORIGINAL_SHA" ] || [ "$_gsize" != "$ORIGINAL_SIZE" ]; then
    rm -f "$_tmp" 2>/dev/null
    die "备份校验失败（sha256=${_got:-读取失败}），未改动目标" 5
  fi
  if ! mv -f "$_tmp" "$BACKUP" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    die "备份落盘失败" 5
  fi
}

create_legacy_backup() {
  mkdir -p "$BACKUP_DIR" 2>/dev/null || die "无法创建备份目录 $BACKUP_DIR" 5
  chmod 700 "$BACKUP_DIR" 2>/dev/null
  _ts=$(date '+%Y%m%d-%H%M%S' 2>/dev/null)
  [ -n "$_ts" ] || _ts=$(date +%s 2>/dev/null)
  _tmp=$BACKUP_DIR/.$TARGET.legacy.$_ts.tmp.$$
  LEGACY_BACKUP=$BACKUP_DIR/$TARGET.legacy.$_ts
  _n=0
  while [ -e "$LEGACY_BACKUP" ]; do
    _n=$((_n + 1))
    LEGACY_BACKUP=$BACKUP_DIR/$TARGET.legacy.$_ts.$(printf '%03d' "$_n")
  done
  if ! "$CP" "$DEX" "$_tmp"; then
    rm -f "$_tmp" 2>/dev/null
    die "备份 旧版 main.dex 失败" 5
  fi
  if ! chmod 600 "$_tmp" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    die "设置 旧版备份权限失败" 5
  fi
  _got=$(sha256_of "$_tmp")
  _gsize=$(file_size "$_tmp")
  if [ "$_got" != "$LEGACY_PATCH_SHA" ] || [ "$_gsize" != "$LEGACY_PATCH_SIZE" ]; then
    rm -f "$_tmp" 2>/dev/null
    die "旧版备份校验失败（sha256=${_got:-读取失败}），未改动目标" 5
  fi
  if ! mv -f "$_tmp" "$LEGACY_BACKUP" 2>/dev/null; then
    rm -f "$_tmp" 2>/dev/null
    die "旧版备份落盘失败" 5
  fi
}

do_apply() {
  collect_state
  cleanup_stale_pending
  case "$STATE" in
    patched)
      printf '兼容性检测：main.dex 已应用，无需重复操作（恢复原版请用 restore）。\n'
      return 0 ;;
    unsupported)
      die "仅支持 Android 15/16/17（SDK 35/36/37），当前 SDK=${SDK}" 2 ;;
    no-target)
      die "找不到 $DEX，未检测到 zygisk-storage-isolation 模块" 2 ;;
    unknown)
      # C14：只有存在有效原版备份且模块版本匹配时 restore --force 才可达；其余情况给出真正可行的出口。
      if [ "$BACKUP_OK" = 1 ] && [ "$SI_MATCH" = 1 ]; then
        die "当前 $TARGET 的 sha256/大小既不是原版也不是补丁版（${SHA:-读取失败}），已拒绝操作；检测到可用的原版备份，可先 restore --force 恢复原版，再 apply" 3
      fi
      if [ "$BACKUP_OK" = 1 ]; then
        # O-02：版本门禁会拒绝 restore --force，不能再把用户引向不可执行的死路。
        die "当前 $TARGET 的 sha256/大小既不是原版也不是补丁版（${SHA:-读取失败}），已拒绝操作；当前文件未知且 zygisk-storage-isolation 版本不匹配（当前 ${SI_VERSION:-版本未知}/${SI_VERSION_CODE:-?}，仅适用于 ${PATCH_FOR_VERSION:-未知版本}/${PATCH_FOR_VERSION_CODE:-?}），无法用原版备份还原；请先确认/恢复 SI 版本到适用版本后再 restore --force，或重装 zygisk-storage-isolation 原版模块后再 apply" 3
      fi
      die "当前 $TARGET 的 sha256/大小既不是原版也不是补丁版（${SHA:-读取失败}），已拒绝操作；没有可用的原版备份，无法恢复原版（restore --force 只在已有原版备份时可用）；可重装 zygisk-storage-isolation 原版模块后再 apply" 3 ;;
    original|patched-legacy) ;;
    *) die "补丁状态异常（$STATE），已取消" 4 ;;
  esac
  if [ "$SI_MATCH" != 1 ]; then
    die "zygisk-storage-isolation 版本不适用（当前 ${SI_VERSION:-版本未知}/${SI_VERSION_CODE:-?}，仅适用于 ${PATCH_FOR_VERSION:-未知版本}/${PATCH_FOR_VERSION_CODE:-?} / $TARGET），未改动目标" 2
  fi

  # 测试钩子：留出窗口把目标改成 patched，验证持锁后会重新读状态，不会覆盖。
  if [ "$SI_TEST" = 1 ] && [ -n "${SI_PATCH_PRELOCK_SLEEP:-}" ]; then
    [ -n "${SI_PATCH_PRELOCK_MARK:-}" ] && : > "$SI_PATCH_PRELOCK_MARK"
    sleep "$SI_PATCH_PRELOCK_SLEEP"
  fi
  acquire_lock
  collect_state
  case "$STATE" in
    patched)
      printf '兼容性检测：main.dex 已应用，无需重复操作（恢复原版请用 restore）。\n'
      return 0 ;;
    original) ;;
    patched-legacy) ;;
    no-target) die "锁定时目标消失：$DEX" 2 ;;
    unknown) die "锁定后目标哈希变化（${SHA:-读取失败}），已取消" 3 ;;
    *) die "锁定后状态异常：$STATE" 4 ;;
  esac
  if [ "$SI_MATCH" != 1 ]; then
    die "锁定后 zygisk-storage-isolation 版本不适用（当前 ${SI_VERSION:-版本未知}），已取消" 2
  fi
  _from_legacy=0
  [ "$STATE" = patched-legacy ] && _from_legacy=1

  [ -f "$ASSET" ] || die "模块缺少兼容性检测资产 $ASSET" 5
  _asha=$(sha256_of "$ASSET")
  _asize=$(file_size "$ASSET")
  [ "$_asha" = "$PATCH_SHA" ] && [ "$_asize" = "$PATCH_SIZE" ] \
    || die "兼容性检测资产校验失败（sha256=${_asha:-读取失败}，大小=${_asize:-读取失败}），未改动目标" 5

  if [ "$_from_legacy" = 1 ]; then
    create_legacy_backup
  else
    create_backup
  fi
  if ! install_file "$ASSET" "$PATCH_SHA" "$PATCH_SIZE"; then
    if [ "$_from_legacy" = 1 ] && [ -f "$LEGACY_BACKUP" ] \
       && install_file "$LEGACY_BACKUP" "$LEGACY_PATCH_SHA" "$LEGACY_PATCH_SIZE"; then
      log_action "APPLY-FAILED target=$TARGET from=legacy rollback=ok backup=$LEGACY_BACKUP"
      die "写入通用补丁失败，已回滚到 旧版（备份：$LEGACY_BACKUP）" 5
    fi
    if [ "$_from_legacy" != 1 ] && [ -f "$BACKUP" ] \
       && install_file "$BACKUP" "$ORIGINAL_SHA" "$ORIGINAL_SIZE"; then
      log_action "APPLY-FAILED target=$TARGET rollback=ok backup=$BACKUP"
      die "写入补丁失败，已自动回滚到原版（备份：$BACKUP）" 5
    fi
    _bk=$BACKUP
    [ "$_from_legacy" = 1 ] && _bk=$LEGACY_BACKUP
    log_action "APPLY-FAILED target=$TARGET from=legacy=$_from_legacy rollback=failed backup=$_bk"
    die "写入补丁失败，且自动回滚失败；请用 restore 或手动从 $_bk 恢复" 6
  fi
  if [ "$_from_legacy" = 1 ]; then
    log_action "APPLY-LEGACY target=$TARGET from=$LEGACY_PATCH_SHA to=$PATCH_SHA backup=$LEGACY_BACKUP"
    printf '已从旧版升级到通用版：%s\n' "$DEX"
  else
    log_action "APPLY target=$TARGET original=$ORIGINAL_SHA patched=$PATCH_SHA backup=$BACKUP"
    printf '已应用补丁：%s\n' "$DEX"
  fi
  mark_pending_reboot || log_action "PENDING-FAILED target=$TARGET"
  printf '重启生效（Zygisk 模块在开机时加载）。\n'
}

do_restore() {
  collect_state
  cleanup_stale_pending
  if [ "$DEX_EXISTS" != 1 ]; then
    die "找不到 $DEX，无法恢复" 2
  fi
  if [ "$SHA" = "$ORIGINAL_SHA" ] && [ "$SIZE" = "$ORIGINAL_SIZE" ]; then
    die "当前已经是原版，无需恢复" 2
  fi
  if [ "$SI_MATCH" != 1 ]; then
    die "zygisk-storage-isolation 版本不匹配（当前 ${SI_VERSION:-版本未知}/${SI_VERSION_CODE:-?}，仅适用于 ${PATCH_FOR_VERSION:-未知版本}/${PATCH_FOR_VERSION_CODE:-?}），已拒绝恢复；版本不匹配时不能用原版备份覆盖" 2
  fi
  _is_legacy=0
  [ "$STATE" = patched-legacy ] && _is_legacy=1
  _backup=$(find_original_backup)
  if [ -z "$_backup" ]; then
    if [ "$_is_legacy" = 1 ]; then
      die "$(legacy_nobackup_hint)" 5
    fi
    die "没有可用的原版备份（$BACKUP_DIR），无法恢复" 5
  fi
  if [ "$SHA" != "$PATCH_SHA" ] && [ "$_is_legacy" != 1 ] && [ "$FORCE" != 1 ]; then
    die "当前 $TARGET 不是已知补丁版（${SHA:-读取失败}）；如确认要用原版备份覆盖，请加 --force" 3
  fi

  acquire_lock
  collect_state
  if [ "$SHA" = "$ORIGINAL_SHA" ] && [ "$SIZE" = "$ORIGINAL_SIZE" ]; then
    die "补丁状态已变化：当前已经是原版，已取消恢复" 4
  fi
  _is_legacy=0
  [ "$STATE" = patched-legacy ] && _is_legacy=1
  if [ "$SHA" != "$PATCH_SHA" ] && [ "$_is_legacy" != 1 ] && [ "$FORCE" != 1 ]; then
    die "补丁状态已变化（${SHA:-读取失败}），已取消恢复" 4
  fi
  _backup=$(find_original_backup)
  if [ -z "$_backup" ]; then
    if [ "$_is_legacy" = 1 ]; then
      die "$(legacy_nobackup_hint)" 5
    fi
    die "没有可用的原版备份（$BACKUP_DIR），已取消恢复" 5
  fi
  _bsha=$(sha256_of "$_backup")
  _bsize=$(file_size "$_backup")
  if [ "$_bsha" != "$ORIGINAL_SHA" ] || [ "$_bsize" != "$ORIGINAL_SIZE" ]; then
    die "选中的备份不是原版（sha256=${_bsha:-读取失败}），已拒绝恢复" 5
  fi

  # 先把操作前的目标留一份，恢复过程中失败可以退回去。
  _cur_sha=$SHA
  _cur_size=$SIZE
  if [ -z "$_cur_sha" ]; then
    die "当前目标 sha256 读取失败，已取消恢复" 3
  fi
  TMP_CUR=$TARGET_DIR/.$TARGET.cur.$$
  if ! "$CP" "$DEX" "$TMP_CUR"; then
    rm -f "$TMP_CUR" 2>/dev/null
    TMP_CUR=
    die "保存当前目标副本失败，未改动目标" 5
  fi
  if ! chmod 600 "$TMP_CUR" 2>/dev/null; then
    rm -f "$TMP_CUR" 2>/dev/null
    TMP_CUR=
    die "设置当前目标副本权限失败，未改动目标" 5
  fi
  _csha=$(sha256_of "$TMP_CUR")
  _csize=$(file_size "$TMP_CUR")
  if [ "$_csha" != "$_cur_sha" ] || [ "$_csize" != "$_cur_size" ]; then
    rm -f "$TMP_CUR" 2>/dev/null
    TMP_CUR=
    die "当前目标副本校验失败（sha256=${_csha:-读取失败}），未改动目标" 5
  fi

  if ! install_file "$_backup" "$ORIGINAL_SHA" "$ORIGINAL_SIZE"; then
    if install_file "$TMP_CUR" "$_cur_sha" "$_cur_size"; then
      log_action "RESTORE-FAILED target=$TARGET rollback=ok backup=$_backup"
      die "恢复原版失败，已回到操作前状态（备份：$_backup）" 5
    fi
    log_action "RESTORE-FAILED target=$TARGET rollback=failed backup=$_backup"
    # 回滚失败时保留操作前副本，别让 EXIT 清理把它删掉。
    _keep=$TMP_CUR
    TMP_CUR=
    die "恢复原版失败，且回滚失败；操作前副本保留在 $_keep" 6
  fi
  rm -f "$TMP_CUR" 2>/dev/null
  TMP_CUR=
  if [ "$_is_legacy" = 1 ]; then
    log_action "RESTORE-LEGACY original=$ORIGINAL_SHA backup=$_backup from=$_cur_sha"
  elif [ "$FORCE" = 1 ] && [ "$_cur_sha" != "$PATCH_SHA" ]; then
    log_action "RESTORE-FORCE original=$ORIGINAL_SHA backup=$_backup from=$_cur_sha"
  else
    log_action "RESTORE original=$ORIGINAL_SHA backup=$_backup"
  fi
  clear_pending_reboot
  printf '已恢复原版：%s\n' "$DEX"
  printf '重启生效（Zygisk 模块在开机时加载）。\n'
}

# ============================================================
# 实验性：companion 握手读失败兜底（.so 单字节补丁）
#
# 背景：zygisk-storage-isolation 的 zygisk_companion_entry 在
#   "4 字节握手读" 返回 EOF/EAGAIN 时没有退出路径，会在非阻塞 socket 上
#   无限重试，把 zn-zygisk-companion32/64 单核打到 100%。更早的 28.x 线
#   根本不读这个 fd，所以没有该问题。
# 修法：每个 ABI 只改 1 个字节，把条件选择（csel/cmov）的 eq 改成 le，
#   让 read() <= 0 走 close+返回。
# 适用：module.prop 声明的 siPatchVersion（当前适配版本）；4 个 ABI 的
#   "原始 sha256" 全部内置白名单，其它版本一律不改（fail-closed）。
# 说明：Zygisk Next 1.4+ 已不再触发该路径，本补丁属预防性修复；
#   文件在 /data/adb/modules/<模块>/zygisk/ 下，改完天然持久化，
#   模块被重刷/升级后会回到原版，届时 check 会重新报 original。
# ============================================================
SO_DIR=$TARGET_DIR/zygisk
SO_BAK_SUFFIX=.sieof-orig

so_abi_info() {
  case "$1" in
    arm64-v8a)
      SO_ORIG_SHA=5b904241f9a4e226e0ec53b40599945845c9db5044672ad9c56d7c6301239fee
      SO_PATCH_SHA=b15ba171325af4576d8a7caecc9d271b72d7d9069921bad73ad5f508615f4ab4
      SO_OFF=42693; SO_OCT='\321'; SO_ORIG_OCT='\001' ;;
    armeabi-v7a)
      SO_ORIG_SHA=3dc3a70cc2cfdf2dd5170d448db509c670ac64664a23f9f06ce89230b2a1e291
      SO_PATCH_SHA=b29ba33743d676d989c045e02bb8f7b1900d541d7b7fa2dffefe8b5d466eecbc
      SO_OFF=32316; SO_OCT='\334'; SO_ORIG_OCT='\004' ;;
    x86)
      SO_ORIG_SHA=0a94c81ba1a20ba4eeddc344c517f2e3eaffd0cb952cb4bcf957772b32870dc0
      SO_PATCH_SHA=c8bbf8ba17464ba4e03fadb4a22497b3fa435be2c1fd3829e0262c193c4a354d
      SO_OFF=40407; SO_OCT='\116'; SO_ORIG_OCT='\104' ;;
    x86_64)
      SO_ORIG_SHA=32b8c6c23c8d634e8325373fd75401fb4627ccc5b0defa4381f93f35d902b30c
      SO_PATCH_SHA=69f5522b97b5d0f27b42f28cdc44761a9a516dff60fce1c3b62dc691181a0096
      SO_OFF=45848; SO_OCT='\116'; SO_ORIG_OCT='\104' ;;
    *) return 1 ;;
  esac
  SO_FILE=$SO_DIR/$1.so
  return 0
}

collect_so_state() {
  SO_STATE=no-target
  SO_BACKUP_OK=0
  SO_VERSION_OK=0
  SO_VERSION=; SO_VERSION_CODE=
  SO_PRESENT=; SO_ORIG=; SO_PATCHED=; SO_UNKNOWN=; SO_NOBAK=
  [ -d "$SO_DIR" ] || return 0
  # 严格版本门禁：只认 module.prop 里声明的当前适配版本 + versionCode
  if [ -r "$MODULE_PROP" ]; then
    SO_VERSION=$(sed -n 's/^version=//p' "$MODULE_PROP" 2>/dev/null | head -1)
    SO_VERSION_CODE=$(sed -n 's/^versionCode=//p' "$MODULE_PROP" 2>/dev/null | head -1)
  fi
  if [ -n "$PATCH_FOR_VERSION" ] && [ "$SO_VERSION" = "$PATCH_FOR_VERSION" ] \
     && { [ -z "$PATCH_FOR_VERSION_CODE" ] || [ "$SO_VERSION_CODE" = "$PATCH_FOR_VERSION_CODE" ]; }; then
    SO_VERSION_OK=1
  fi
  _n=0
  for _abi in arm64-v8a armeabi-v7a x86 x86_64; do
    so_abi_info "$_abi" || continue
    [ -f "$SO_FILE" ] || continue
    _n=$((_n + 1))
    SO_PRESENT="$SO_PRESENT${SO_PRESENT:+,}$_abi"
    _sha=$(sha256_of "$SO_FILE")
    _bak=$SO_FILE$SO_BAK_SUFFIX
    if [ ! -f "$_bak" ] || [ "$(sha256_of "$_bak")" != "$SO_ORIG_SHA" ]; then
      SO_NOBAK="$SO_NOBAK${SO_NOBAK:+,}$_abi"
    fi
    if [ "$_sha" = "$SO_ORIG_SHA" ]; then
      SO_ORIG="$SO_ORIG${SO_ORIG:+,}$_abi"
    elif [ "$_sha" = "$SO_PATCH_SHA" ]; then
      SO_PATCHED="$SO_PATCHED${SO_PATCHED:+,}$_abi"
    else
      SO_UNKNOWN="$SO_UNKNOWN${SO_UNKNOWN:+,}$_abi"
    fi
  done
  if [ "$_n" = 0 ]; then SO_STATE=no-target; return 0; fi
  if [ "$SO_VERSION_OK" != 1 ]; then
    SO_STATE=version-mismatch
  elif [ -n "$SO_UNKNOWN" ]; then
    SO_STATE=unknown
  elif [ -z "$SO_ORIG" ]; then
    SO_STATE=patched
  elif [ -z "$SO_PATCHED" ]; then
    SO_STATE=original
  else
    SO_STATE=partial
  fi
  if [ -n "$SO_NOBAK" ]; then SO_BACKUP_OK=0; else SO_BACKUP_OK=1; fi
}

print_so_check() {
  printf 'SO_STATE=%s\n' "$SO_STATE"
  printf 'SO_MODULE=%s\n' "$PATCH_FOR_MODULE"
  printf 'SO_TARGET_VERSION=%s\n' "${PATCH_FOR_VERSION:-}"
  printf 'SO_TARGET_VERSION_CODE=%s\n' "${PATCH_FOR_VERSION_CODE:-}"
  printf 'SO_VERSION=%s\n' "${SO_VERSION:-}"
  printf 'SO_VERSION_CODE=%s\n' "${SO_VERSION_CODE:-}"
  printf 'SO_VERSION_OK=%s\n' "${SO_VERSION_OK:-0}"
  printf 'SO_DIR=%s\n' "$SO_DIR"
  printf 'SO_PRESENT=%s\n' "$SO_PRESENT"
  printf 'SO_ORIGINAL=%s\n' "$SO_ORIG"
  printf 'SO_PATCHED=%s\n' "$SO_PATCHED"
  printf 'SO_UNKNOWN=%s\n' "$SO_UNKNOWN"
  printf 'SO_BACKUP_OK=%s\n' "${SO_BACKUP_OK:-0}"
  printf 'SO_BACKUP_MISSING=%s\n' "$SO_NOBAK"
}

# 杀掉现有 companion，让 ZN 用新 .so 重新拉起（有请求时会自动重建）。
# 没有 pgrep 的环境（部分 toybox）回退到 ps，避免静默不生效。
so_reload() {
  if command -v pgrep >/dev/null 2>&1; then
    _pids=$(pgrep -f 'zygisk-companion.*zygisk-storage-isolation' 2>/dev/null)
  else
    _pids=$(ps -A -o PID,ARGS 2>/dev/null \
      | grep 'zygisk-companion' | grep 'zygisk-storage-isolation' | grep -v grep \
      | awk '{print $1}')
  fi
  if [ -n "$_pids" ]; then
    kill $_pids 2>/dev/null
    if [ $? -eq 0 ]; then SO_RELOAD=1; else SO_RELOAD=0; fi
  else
    SO_RELOAD=0
  fi
}

# 原地改 1 个字节（不截断、不换 inode）。ZN 在开机时把 .so 的 fd 缓存住了，
# 换 inode（mv/rename）不会生效，所以必须原地写。
so_write_byte() {   # $1=file $2=octal-escape $3=offset
  printf '%b' "$2" | dd of="$1" bs=1 seek="$3" conv=notrunc 2>/dev/null
}

# 保证原版备份存在；没有就从当前文件反推（单字节可逆，不需要网络/原包）
so_ensure_backup() {   # $1=abi
  so_abi_info "$1" || return 1
  _bak=$SO_FILE$SO_BAK_SUFFIX
  if [ -f "$_bak" ] && [ "$(sha256_of "$_bak")" = "$SO_ORIG_SHA" ]; then
    return 0
  fi
  _cur=$(sha256_of "$SO_FILE")
  "$CP" -p "$SO_FILE" "$_bak" 2>/dev/null || return 1
  if [ "$_cur" = "$SO_PATCH_SHA" ]; then
    so_write_byte "$_bak" "$SO_ORIG_OCT" "$SO_OFF" || { rm -f "$_bak"; return 1; }
  fi
  chmod 600 "$_bak" 2>/dev/null
  if [ "$(sha256_of "$_bak")" != "$SO_ORIG_SHA" ]; then
    rm -f "$_bak" 2>/dev/null
    return 1
  fi
  return 0
}

so_restore_one() {   # $1=abi
  so_abi_info "$1" || return 1
  _cur=$(sha256_of "$SO_FILE")
  [ "$_cur" = "$SO_ORIG_SHA" ] && return 0
  [ "$_cur" = "$SO_PATCH_SHA" ] || return 1
  so_write_byte "$SO_FILE" "$SO_ORIG_OCT" "$SO_OFF" || return 1
  [ "$(sha256_of "$SO_FILE")" = "$SO_ORIG_SHA" ] || return 1
  return 0
}

# 从 .sieof-orig 整份写回（unknown 状态的恢复通道；只在备份校验严格通过时用）
so_restore_from_backup() {   # $1=abi
  so_abi_info "$1" || return 1
  _bak=$SO_FILE$SO_BAK_SUFFIX
  [ -f "$_bak" ] || return 1
  [ "$(sha256_of "$_bak")" = "$SO_ORIG_SHA" ] || return 1
  cat "$_bak" > "$SO_FILE" 2>/dev/null || return 1
  [ "$(sha256_of "$SO_FILE")" = "$SO_ORIG_SHA" ] || return 1
  return 0
}

so_apply_one() {     # $1=abi；0=成功，1=失败已回滚，2=失败且回滚失败
  so_abi_info "$1" || return 1
  so_ensure_backup "$1" || return 1
  _cur=$(sha256_of "$SO_FILE")
  [ "$_cur" = "$SO_PATCH_SHA" ] && return 0
  [ "$_cur" = "$SO_ORIG_SHA" ] || return 1
  so_write_byte "$SO_FILE" "$SO_OCT" "$SO_OFF" || return 1
  if [ "$(sha256_of "$SO_FILE")" = "$SO_PATCH_SHA" ]; then
    return 0
  fi
  # 写坏：立刻回滚并复核；回滚也失败再用备份整份恢复
  so_write_byte "$SO_FILE" "$SO_ORIG_OCT" "$SO_OFF"
  if [ "$(sha256_of "$SO_FILE")" = "$SO_ORIG_SHA" ]; then
    return 1
  fi
  if so_restore_from_backup "$1"; then
    return 1
  fi
  printf 'si-patch: %s 写入失败且回滚失败；有效原版备份：%s\n' \
    "$SO_FILE" "$SO_FILE$SO_BAK_SUFFIX" >&2
  return 2
}

do_so_apply() {
  mkdir -p "$DATA" 2>/dev/null
  collect_so_state
  case "$SO_STATE" in
    no-target)
      die "未找到 $SO_DIR 下的模块 .so（未安装/未启用 $PATCH_FOR_MODULE）" 3 ;;
    version-mismatch)
      die "增强模块版本不匹配：当前 ${SO_VERSION:-未知}（versionCode ${SO_VERSION_CODE:-?}），仅支持 ${PATCH_FOR_VERSION}（versionCode ${PATCH_FOR_VERSION_CODE}）。该问题只在这一版存在，其它版本不做任何修改。" 4 ;;
    unknown)
      die "存在未知版本的 .so（$SO_UNKNOWN），不在支持范围，未做任何修改" 4 ;;
  esac
  [ -n "$SO_PRESENT" ] || die "没有可处理的 ABI" 4
  acquire_lock
  _was=$SO_STATE
  _ok=
  for _abi in $(printf '%s' "$SO_PRESENT" | tr ',' ' '); do
    so_apply_one "$_abi"; _rc=$?
    if [ "$_rc" = 0 ]; then
      _ok="$_ok${_ok:+,}$_abi"
    elif [ "$_rc" = 2 ]; then
      log_action "SO-PATCH-FATAL abi=$_abi module=$PATCH_FOR_MODULE"
      die "给 $_abi 写入失败且回滚失败；请在应用里用「还原原版」，或执行 sh $0 so restore --force 从备份恢复" 6
    else
      die "给 $_abi 写补丁失败（已回滚到原版），未完成" 5
    fi
  done
  log_action "SO-PATCH abis=$_ok module=$PATCH_FOR_MODULE was=$_was"
  so_reload
  if [ "$_was" = patched ]; then
    printf '已是补丁版：%s（原版备份已校验/补齐）\n' "$_ok"
  elif [ "$_was" = partial ]; then
    printf '已补齐 companion 空转修复：%s\n' "$_ok"
  else
    printf '已应用 companion 空转修复：%s\n' "$_ok"
  fi
  printf '原地改 1 字节（保持同一 inode），原版备份后缀 %s。\n' "$SO_BAK_SUFFIX"
  if [ "$SO_RELOAD" = 1 ]; then
    printf '已让 companion 重新加载，通常无需重启；若仍不生效请重启手机。\n'
  else
    printf '当前没有运行的 companion；下次有请求时会自动用新文件重建。\n'
  fi
}

do_so_restore() {
  mkdir -p "$DATA" 2>/dev/null
  collect_so_state
  case "$SO_STATE" in
    no-target) die "未找到 $SO_DIR 下的模块 .so" 3 ;;
    original)
      printf '当前已是原版，无需还原。\n'
      return 0 ;;
    version-mismatch)
      if [ "$SO_FORCE" != 1 ]; then
        if [ -n "$SO_PATCHED" ]; then
          # 版本不匹配也允许撤掉我们打过的补丁：按哈希识别，与模块版本无关
          :
        else
          die "增强模块版本不匹配：当前 ${SO_VERSION:-未知}，仅支持 ${PATCH_FOR_VERSION}；当前没有本工具打过的补丁，未做任何修改" 4
        fi
      fi ;;
    unknown)
      [ "$SO_FORCE" = 1 ] || die "存在未知版本的 .so（$SO_UNKNOWN），不在支持范围；若 .sieof-orig 备份有效，可用 so restore --force 从备份恢复" 4 ;;
  esac
  if [ "$SO_FORCE" = 1 ]; then
    _list=$SO_PRESENT
    _mode=backup
  else
    _list=$SO_PATCHED
    _mode=byte
  fi
  [ -n "$_list" ] || die "没有可还原的 ABI" 4
  acquire_lock
  _ok=
  for _abi in $(printf '%s' "$_list" | tr ',' ' '); do
    if [ "$_mode" = backup ]; then
      if ! so_restore_from_backup "$_abi"; then
        die "从备份恢复 $_abi 失败（备份缺失或校验不符）" 5
      fi
    else
      if ! so_restore_one "$_abi"; then
        die "还原 $_abi 失败（写回校验不符）" 5
      fi
    fi
    _ok="$_ok${_ok:+,}$_abi"
  done
  log_action "SO-RESTORE abis=$_ok mode=$_mode module=$PATCH_FOR_MODULE"
  so_reload
  printf '已还原原版：%s\n' "$_ok"
  [ "$SO_RELOAD" = 1 ] && printf '已让 companion 重新加载。\n'
  return 0
}

case "${1:-}" in
  check) collect_state; print_check ;;
  status) collect_state; status_line ;;
  apply) do_apply ;;
  restore)
    case "${2:-}" in
      '') ;;
      --force) FORCE=1 ;;
      *)
        printf '用法：sh %s restore [--force]\n' "${0##*/}" >&2
        exit 1 ;;
    esac
    do_restore ;;
  so)
    SO_FORCE=0
    _sub=${2:-}
    if [ "$_sub" = restore ] && [ "${3:-}" = --force ]; then SO_FORCE=1; fi
    case "$_sub" in
      check)   collect_so_state; print_so_check ;;
      apply)   do_so_apply ;;
      restore) do_so_restore ;;
      *)
        printf '用法：sh %s so check|apply|restore [--force]\n' "${0##*/}" >&2
        exit 1 ;;
    esac ;;
  *)
    printf '用法：sh %s check|status|apply|restore [--force] | so check|apply|restore [--force]\n' "${0##*/}" >&2
    exit 1 ;;
esac
exit 0

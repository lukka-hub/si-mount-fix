#!/bin/sh
# 生成当前版本灰测交付物（在仓库根目录执行：sh tools/release-graytest.sh）
#
# 版本/versionCode 从 module.prop 读取，输出目录也按版本生成：
#   /sdcard/Download/DSH-Go/si-mount-fix-<version>/ + 工作区 dist/<version>/
#
# 产物：
#   si-mount-fix-<version>.zip     构建产物（= si-mount-fix.zip 的副本）
#   gray-test.sh                设备侧灰测脚本（tools/gray-test.sh）
#   gray-test-manifest.txt      版本/哈希清单（脚本用它核对安装内容）
#   README-GRAY-TEST.md         灰测说明（docs/gray-test.md）
#
# 环境：
#   SKIP_BUILD=1   不重新构建，直接用已有的 si-mount-fix.zip
#                  （NF-01：复用前把 zip 内全部打包文件与当前仓库逐一比对，任何差异都报错退出）
#   OUTDIR=...     覆盖设备侧输出目录
#   WORKDIR=...    覆盖工作区留档目录（默认 dist/<version>）
# 清单额外记录源码身份（NEW-REL-03）：commit=<短 sha>、dirty=<未提交项数>；
# git 不可用时两者为 unknown。工作树脏时输出“交付包含未提交改动”的警告（不失败）。
set -eu
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." || exit 1

ZIP=si-mount-fix.zip
V=$(sed -n 's/^version=//p' module.prop | head -1)      # 形如 v2.2.3
VC=$(sed -n 's/^versionCode=//p' module.prop | head -1) # 形如 2230
[ -n "$V" ] && [ -n "$VC" ] || { echo "release: module.prop 缺少 version/versionCode" >&2; exit 1; }
OUTDIR=${OUTDIR:-/sdcard/Download/DSH-Go/si-mount-fix-$V}
WORKDIR=${WORKDIR:-dist/$V}

say() { printf '%s\n' "$*"; }
die() { printf 'release: %s\n' "$*" >&2; exit 1; }
sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
fsize() { wc -c < "$1" 2>/dev/null | tr -d '[:space:]'; }

# NF-01（O-01）：SKIP_BUILD=1 复用 zip 时的校验清单 = tools/build.sh 的 FILES 白名单。
# 打包文件增删时两处必须同步；这里漏同步只会“多报差异”，不会静默放行旧包。
VERIFY_FILES='module.prop README.md CHANGELOG.md LICENSE service.sh action.sh uninstall.sh'
VERIFY_FILES="$VERIFY_FILES scripts/si-mount-eventd.sh scripts/fix-si-mounts.sh scripts/supervisor.sh"
VERIFY_FILES="$VERIFY_FILES scripts/restart.sh scripts/list-apps.sh scripts/result.sh"
VERIFY_FILES="$VERIFY_FILES scripts/si-patch.sh scripts/si-multiapp.sh scripts/si-config.awk"
VERIFY_FILES="$VERIFY_FILES webroot/index.html"
VERIFY_FILES="$VERIFY_FILES META-INF/com/google/android/update-binary META-INF/com/google/android/updater-script"
VERIFY_FILES="$VERIFY_FILES assets/main.dex"
REL_NDIFF=0
REL_DIFFS=
rel_diff() {
  REL_DIFFS="${REL_DIFFS}  - $1
"
  REL_NDIFF=$((REL_NDIFF + 1))
}

# ---------- 0) 源码身份（NEW-REL-03） ----------
COMMIT=unknown
DIRTY=unknown
if command -v git >/dev/null 2>&1; then
  _commit=$(git rev-parse --short HEAD 2>/dev/null || true)
  if [ -n "$_commit" ]; then
    COMMIT=$_commit
    _dirty=$(git status --porcelain 2>/dev/null | wc -l | tr -d '[:space:]')
    case "$_dirty" in
      ''|*[!0-9]*) DIRTY=unknown ;;
      *) DIRTY=$_dirty ;;
    esac
  fi
fi
if [ "$DIRTY" = unknown ]; then
  say "提示：无法读取 git 源码身份（git 不可用或不在 git 仓库内），commit/dirty 记为 unknown"
elif [ "$DIRTY" -gt 0 ]; then
  printf 'release: 警告：交付包含未提交改动（工作树 %s 项未提交，commit=%s）\n' \
    "$DIRTY" "$COMMIT" >&2
fi

# ---------- 1) 构建（或复用） ----------
if [ "${SKIP_BUILD:-0}" = 1 ]; then
  [ -f "$ZIP" ] || die "SKIP_BUILD=1 但没有 $ZIP"
  # NF-01（O-01）：复用旧 zip 前必须确认它和当前工作树完全一致，避免交付缺本轮修复的旧包。
  command -v unzip >/dev/null 2>&1 \
    || die "SKIP_BUILD=1 需要 unzip 校验复用 zip；请安装 unzip 或去掉 SKIP_BUILD 重新构建"
  command -v sha256sum >/dev/null 2>&1 \
    || die "SKIP_BUILD=1 需要 sha256sum 校验复用 zip"
  _vdir=$(mktemp -d "${TMPDIR:-/tmp}/relzip.XXXXXX" 2>/dev/null \
    || mktemp -d /tmp/relzip.XXXXXX 2>/dev/null || true)
  if [ -z "$_vdir" ]; then
    _vdir=./.relzip.$$
    mkdir -p "$_vdir" || die "无法创建临时目录校验复用 zip"
  fi
  mkdir -p "$_vdir/x" || { rm -rf "$_vdir"; die "无法创建临时目录校验复用 zip"; }
  # 解包到临时目录：zip 内每个文件都参与比对（含白名单外的多余条目）。
  case "$ZIP" in
    /*) _zip_abs=$ZIP ;;
    *)  _zip_abs=$PWD/$ZIP ;;
  esac
  if ! ( cd "$_vdir/x" && unzip -q "$_zip_abs" ) 2>/dev/null; then
    rm -rf "$_vdir"
    die "复用 zip 无法完整解包（文件损坏或 unzip 失败），拒绝交付；请重新构建（不要 SKIP_BUILD）"
  fi
  REL_NDIFF=0
  REL_DIFFS=
  # 校验范围：文件内容（sha256 + 大小）逐字节比对；目录条目/权限不进包语义，由构建自检负责，这里忽略。
  # 1) 白名单内每个文件：zip 与工作树必须同名同内容（逐字节 sha256 + 大小）。
  for _f in $VERIFY_FILES; do
    if [ ! -f "$_f" ]; then
      rel_diff "仓库缺少构建白名单文件 $_f（tools/build.sh 的 FILES 与校验清单不同步）"
      continue
    fi
    if [ ! -f "$_vdir/x/$_f" ]; then
      rel_diff "zip 缺少 $_f"
      continue
    fi
    _zsha=$(sha "$_vdir/x/$_f")
    _zsize=$(fsize "$_vdir/x/$_f")
    _csha=$(sha "$_f")
    _csize=$(fsize "$_f")
    if [ "$_zsha" != "$_csha" ] || [ "$_zsize" != "$_csize" ]; then
      rel_diff "内容不一致：$_f（zip ${_zsize:-?} B / ${_zsha:-?}；仓库 ${_csize:-?} B / ${_csha:-?}）"
    fi
  done
  # 2) 反方向：zip 内不允许出现白名单之外的文件。
  ( cd "$_vdir/x" && find . -type f | sed 's|^\./||' | sort ) > "$_vdir/zipfiles" 2>/dev/null || true
  while IFS= read -r _f; do
    [ -n "$_f" ] || continue
    case " $VERIFY_FILES " in
      *" $_f "*) ;;
      *) rel_diff "zip 内多出白名单外文件 $_f" ;;
    esac
  done < "$_vdir/zipfiles"
  _zv=
  _zvc=
  if [ -f "$_vdir/x/module.prop" ]; then
    _zv=$(sed -n 's/^version=//p' "$_vdir/x/module.prop" | head -1)
    _zvc=$(sed -n 's/^versionCode=//p' "$_vdir/x/module.prop" | head -1)
  fi
  rm -rf "$_vdir"
  if [ "$REL_NDIFF" != 0 ]; then
    printf 'release: 复用 zip 与当前仓库不一致（%s 处差异），拒绝交付（zip module.prop %s/%s，当前 %s/%s）：\n' \
      "$REL_NDIFF" "${_zv:-?}" "${_zvc:-?}" "$V" "$VC" >&2
    printf '%s' "$REL_DIFFS" >&2
    die "请重新构建（sh tools/build.sh），不要用 SKIP_BUILD=1 复用旧包"
  fi
  say "复用 zip 校验通过：$(printf '%s\n' $VERIFY_FILES | wc -l | tr -d '[:space:]') 个打包文件与当前仓库逐一一致（module.prop $V/$VC）"
else
  rm -f "$ZIP"
  sh tools/build.sh || die "构建失败（测试/自检未过）"
fi
[ -f "$ZIP" ] || die "构建后缺少 $ZIP"

# ---------- 2) 收集哈希 ----------
[ -n "$(sha "$ZIP" 2>/dev/null)" ] || die "sha256sum 不可用"
ZIP_SHA=$(sha "$ZIP")
FIX_SHA=$(sha scripts/fix-si-mounts.sh)
EVENTD_SHA=$(sha scripts/si-mount-eventd.sh)
DEX_SHA=$(sha assets/main.dex)
GRAY_SHA=$(sha tools/gray-test.sh)
[ -n "$FIX_SHA" ] && [ -n "$EVENTD_SHA" ] && [ -n "$DEX_SHA" ] || die "文件哈希计算失败"

# ---------- 3) 清单 ----------
mkdir -p "$OUTDIR" "$WORKDIR" || die "无法创建输出目录"
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/graytest.XXXXXX" 2>/dev/null || mktemp -d 2>/dev/null || echo "$WORKDIR/.tmp")
mkdir -p "$TMPD"
cat > "$TMPD/gray-test-manifest.txt" <<EOF
# si-mount-fix 灰测清单（由 tools/release-graytest.sh 生成，勿手改）
version=$V
versionCode=$VC
commit=$COMMIT
dirty=$DIRTY
zip=si-mount-fix-$V.zip
zip_sha256=$ZIP_SHA
sha_fix=$FIX_SHA
sha_eventd=$EVENTD_SHA
sha_dex=$DEX_SHA
sha_gray_test=$GRAY_SHA
EOF

cp -f "$ZIP" "$TMPD/si-mount-fix-$V.zip"
cp -f tools/gray-test.sh "$TMPD/gray-test.sh"
cp -f docs/gray-test.md "$TMPD/README-GRAY-TEST.md"
chmod 755 "$TMPD/gray-test.sh"
# 交付说明/诊断脚本/更新日志：存在时一并交付并计入 SHA256SUMS。
if [ -f docs/delivery-notes.md ]; then cp -f docs/delivery-notes.md "$TMPD/DELIVERY-NOTES.md"; fi
if [ -f tools/si-diag.sh ]; then cp -f tools/si-diag.sh "$TMPD/si-diag.sh"; chmod 755 "$TMPD/si-diag.sh"; fi
if [ -f CHANGELOG.md ]; then cp -f CHANGELOG.md "$TMPD/CHANGELOG.md"; fi
# 脚本与说明里的调用路径按交付目录写；清单文件名固定。
# SHA256SUMS 只列“本交付目录内真实存在的文件”，保证用户在目录里
# `sha256sum -c SHA256SUMS` 全 OK；安装后模块内文件的哈希见 gray-test-manifest.txt。
# SHA256SUMS 覆盖交付目录内除自身外的全部文件，保证 `sha256sum -c` 全 OK。
( cd "$TMPD" && for f in *; do [ "$f" = SHA256SUMS ] && continue; printf '%s  %s\n' "$(sha "$f")" "$f"; done ) > "$TMPD/SHA256SUMS"

# ---------- 4) 交付 ----------
for d in "$WORKDIR" "$OUTDIR"; do
  mkdir -p "$d"
  cp -f "$TMPD/"* "$d/"
done
rm -rf "$TMPD"

say "== 灰测交付物 =="
say "设备目录：$OUTDIR"
say "工作区留档：$WORKDIR"
say "  si-mount-fix-$V.zip    $(wc -c < "$WORKDIR/si-mount-fix-$V.zip" | tr -d '[:space:]') B  sha256=$ZIP_SHA"
say "  gray-test.sh           sha256=$GRAY_SHA"
say "  gray-test-manifest.txt / README-GRAY-TEST.md / SHA256SUMS"
say ""
say "手机上的运行方式："
say "  su -c 'sh $OUTDIR/gray-test.sh'"
say "  su -c 'sh $OUTDIR/gray-test.sh --full'   # 受控 kill MediaProvider 自愈实验（会二次确认）"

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
#   OUTDIR=...     覆盖设备侧输出目录
#   WORKDIR=...    覆盖工作区留档目录（默认 dist/<version>）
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


# ---------- 1) 构建（或复用） ----------
if [ "${SKIP_BUILD:-0}" = 1 ]; then
  [ -f "$ZIP" ] || die "SKIP_BUILD=1 但没有 $ZIP"
  say "跳过构建，复用 $ZIP"
else
  rm -f "$ZIP"
  sh tools/build.sh || die "构建失败（测试/自检未过）"
fi
[ -f "$ZIP" ] || die "构建后缺少 $ZIP"

# ---------- 2) 收集哈希 ----------
sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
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

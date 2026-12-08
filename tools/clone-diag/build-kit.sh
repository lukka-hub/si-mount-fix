#!/usr/bin/env bash
# shellcheck shell=bash
# build-kit.sh — 把 clone-diag 诊断包组装到手机目录并打 zip。
#
# 用法（在仓库根目录或任意位置执行）：
#   bash tools/clone-diag/build-kit.sh [--apk <探针 APK>] [--outdir <输出目录>]
#
# 默认：
#   APK   = <仓库>/probe/DCIMGrid-cloneprobe.apk
#   OUT   = /sdcard/Download/DSH-Go/clone-diag
#
# 产物：
#   clone-diag.sh / README-CLONE-DIAG.md / DCIMGrid-cloneprobe.apk / SHA256SUMS
#   <outdir>/clone-diag-kit-<日期>.zip（以上 4 个文件的 zip）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APK="$ROOT/probe/DCIMGrid-cloneprobe.apk"
OUT=/sdcard/Download/DSH-Go/clone-diag
SRC="$ROOT/tools/clone-diag"
KIT_VERSION=1.5

while [ $# -gt 0 ]; do
  case "$1" in
    --apk) shift; APK=${1:?--apk 需要路径} ;;
    --outdir) shift; OUT=${1:?--outdir 需要路径} ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
  shift
done

for f in "$SRC/clone-diag.sh" "$SRC/README-CLONE-DIAG.md" "$APK"; do
  [ -f "$f" ] || { echo "缺少文件: $f" >&2; exit 1; }
done
command -v sha256sum >/dev/null 2>&1 || { echo "缺少 sha256sum" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "缺少 python3（用于 zip）" >&2; exit 1; }

mkdir -p "$OUT"
rm -f "$OUT/clone-diag.sh" "$OUT/README-CLONE-DIAG.md" "$OUT/DCIMGrid-cloneprobe.apk" \
      "$OUT/KIT-VERSION.txt" "$OUT/SHA256SUMS" "$OUT"/clone-diag-kit-*.zip
cp "$SRC/clone-diag.sh" "$OUT/clone-diag.sh"
cp "$SRC/README-CLONE-DIAG.md" "$OUT/README-CLONE-DIAG.md"
cp "$APK" "$OUT/DCIMGrid-cloneprobe.apk"
printf 'clone-diag kit v%s\n' "$KIT_VERSION" > "$OUT/KIT-VERSION.txt"

( cd "$OUT" && sha256sum clone-diag.sh README-CLONE-DIAG.md KIT-VERSION.txt DCIMGrid-cloneprobe.apk > SHA256SUMS )

DATE=$(date +%Y%m%d)
ZIP="$OUT/clone-diag-kit-v$KIT_VERSION-$DATE.zip"
python3 - "$OUT" "$ZIP" <<'PY'
import sys, zipfile, os
outdir, zippath = sys.argv[1], sys.argv[2]
names = ["clone-diag.sh", "README-CLONE-DIAG.md", "KIT-VERSION.txt", "DCIMGrid-cloneprobe.apk", "SHA256SUMS"]
with zipfile.ZipFile(zippath, "w", zipfile.ZIP_DEFLATED) as z:
    for n in names:
        p = os.path.join(outdir, n)
        if not os.path.isfile(p):
            raise SystemExit("missing: " + p)
        z.write(p, n)
print("wrote", zippath, os.path.getsize(zippath), "bytes")
PY

echo
echo "== 产物 =="
ls -l "$OUT/clone-diag.sh" "$OUT/README-CLONE-DIAG.md" "$OUT/KIT-VERSION.txt" "$OUT/DCIMGrid-cloneprobe.apk" "$OUT/SHA256SUMS" "$ZIP"
echo
echo "== SHA256SUMS =="
cat "$OUT/SHA256SUMS"
echo
echo "== kit sha256 =="
sha256sum "$ZIP"

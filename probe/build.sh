#!/usr/bin/env bash
# Build the clone/分身 isolation probe APK from probe/src.
# Keeps the original DCIMGrid.apk and the old DCIMGrid-fullprobe.apk untouched;
# output is DCIMGrid-cloneprobe.apk (versionCode 4 / 1.4-cloneprobe).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SDK="${ANDROID_SDK_ROOT:-/opt/android-sdk}"
BT="$SDK/build-tools/35.0.0"
PLATFORM="$SDK/platforms/android-35"
AJ="$PLATFORM/android.jar"
LINK_JAR="${LINK_JAR:-$SDK/platforms/android-30/android.jar}"
AAPT2="${AAPT2:-$(command -v aapt2 || printf %s /usr/bin/aapt2)}"
ZIPALIGN="${ZIPALIGN:-$(command -v zipalign || printf %s /usr/bin/zipalign)}"
D8="${D8:-$BT/d8}"
APKSIGNER="${APKSIGNER:-$BT/apksigner}"

KEYSTORE="${KEYSTORE:-/root/workspace/si-probe-app/debug.keystore}"
KS_PASS="${KS_PASS:-android}"
KEY_PASS="${KEY_PASS:-android}"
KS_ALIAS="${KS_ALIAS:-androiddebugkey}"
EXPECT_SHA256="${EXPECT_SHA256:-14:26:36:32:5C:5B:D2:8D:02:42:2E:7B:83:AC:17:B8:3F:D3:A4:4D:27:CB:0A:04:BA:27:AC:20:AE:D5:9A:ED}"

VERSION_CODE=4
VERSION_NAME="1.4-cloneprobe"
OUT="$ROOT/build-cloneprobe"
APK="$ROOT/DCIMGrid-cloneprobe.apk"

for f in "$AAPT2" "$ZIPALIGN" "$D8" "$APKSIGNER" "$AJ" "$KEYSTORE"; do
    if [ ! -e "$f" ]; then
        echo "missing: $f" >&2
        exit 1
    fi
done

rm -rf "$OUT"
rm -f "$APK" "$APK.idsig"
mkdir -p "$OUT/classes" "$OUT/dex"

echo "== aapt2 link"
# 本机是 arm64，官方 build-tools 二进制是 x86-64 无法执行，aapt2 来自 Debian 包（2.19），
# 解析不了 API35 扩展 android.jar 的 resources.arsc；清单/资源链接回退到 API23 平台 jar
# （只用它的资源表；javac/d8 仍用 API35 android.jar）。SDK 树里放好 symlink 即可。
link_apk() {
    "$AAPT2" link \
        -o "$OUT/base.apk" \
        -I "$1" \
        --manifest "$ROOT/AndroidManifest.xml" \
        --min-sdk-version 29 \
        --target-sdk-version 35 \
        --version-code "$VERSION_CODE" \
        --version-name "$VERSION_NAME"
}
if ! link_apk "$LINK_JAR"; then
    echo "warn: aapt2 cannot parse LINK_JAR=$LINK_JAR, trying fallback resource jar" >&2
    rm -f "$OUT/base.apk"
    FALLBACK_JAR="$SDK/platforms/android-23/android.jar"
    if [ -f "$FALLBACK_JAR" ]; then
        link_apk "$FALLBACK_JAR"
        echo "warn: used fallback resource jar $FALLBACK_JAR" >&2
    else
        echo "missing fallback resource jar: $FALLBACK_JAR" >&2
        exit 1
    fi
fi

echo "== javac"
# shellcheck disable=SC2046
javac -encoding UTF-8 -source 8 -target 8 -Xlint:-options \
    -bootclasspath "$AJ" -classpath "$AJ" \
    -d "$OUT/classes" \
    $(find "$ROOT/src" -name '*.java' | sort)

echo "== d8"
# shellcheck disable=SC2046
"$D8" --lib "$AJ" --min-api 29 --output "$OUT/dex" \
    $(find "$OUT/classes" -name '*.class' | sort)

echo "== package dex"
cp "$OUT/base.apk" "$OUT/withdex.apk"
python3 - "$OUT/withdex.apk" "$OUT/dex/classes.dex" <<'PY'
import os
import sys
import zipfile

apk, dex = sys.argv[1], sys.argv[2]
tmp = apk + ".tmp"
with zipfile.ZipFile(apk) as zin, zipfile.ZipFile(tmp, "w") as zout:
    for item in zin.infolist():
        if item.filename == "classes.dex":
            continue
        zout.writestr(item, zin.read(item.filename))
    zout.write(dex, "classes.dex", compress_type=zipfile.ZIP_DEFLATED)
os.replace(tmp, apk)
PY

echo "== zipalign"
"$ZIPALIGN" -f 4 "$OUT/withdex.apk" "$OUT/aligned.apk"

echo "== apksigner"
"$APKSIGNER" sign \
    --ks "$KEYSTORE" \
    --ks-key-alias "$KS_ALIAS" \
    --ks-pass "pass:$KS_PASS" \
    --key-pass "pass:$KEY_PASS" \
    --v4-signing-enabled false \
    --out "$APK" \
    "$OUT/aligned.apk"

echo "== verify"
"$APKSIGNER" verify --print-certs "$APK" | tee "$OUT/apksigner-verify.txt"

NEW_FP="$("$APKSIGNER" verify --print-certs "$APK" \
    | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | head -1 \
    | tr 'A-F' 'a-f')"
EXPECT_NORM="$(printf '%s' "$EXPECT_SHA256" | tr -d ':' | tr 'A-F' 'a-f')"
if [ -z "$NEW_FP" ] || [ "$NEW_FP" != "$EXPECT_NORM" ]; then
    echo "SHA256 mismatch: got '$NEW_FP' expected '$EXPECT_NORM'" >&2
    exit 1
fi
echo "SHA256 OK: $NEW_FP"

if [ -f "$ROOT/DCIMGrid.apk" ]; then
    ORIG_FP="$("$APKSIGNER" verify --print-certs "$ROOT/DCIMGrid.apk" \
        | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | head -1 \
        | tr 'A-F' 'a-f')"
    if [ "$ORIG_FP" != "$NEW_FP" ]; then
        echo "signature differs from original DCIMGrid.apk: $ORIG_FP != $NEW_FP" >&2
        exit 1
    fi
    echo "signature matches original DCIMGrid.apk"
fi

"$AAPT2" dump badging "$APK" | tee "$OUT/badging.txt" | head -5
if ! grep -q "package: name='dev.si.dcimgrid'" "$OUT/badging.txt"; then
    echo "badging: package mismatch" >&2
    exit 1
fi
if ! grep -q "versionCode='4'" "$OUT/badging.txt"; then
    echo "badging: versionCode mismatch" >&2
    exit 1
fi
if ! grep -q "versionName='1.4-cloneprobe'" "$OUT/badging.txt"; then
    echo "badging: versionName mismatch" >&2
    exit 1
fi
"$AAPT2" dump permissions "$APK" | tee "$OUT/permissions.txt"

sha256sum "$APK" | tee "$OUT/sha256.txt"
ls -l "$APK"

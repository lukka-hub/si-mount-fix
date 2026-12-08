#!/system/bin/sh
# 发布一致性测试（C25 / NEW-REL-05）：发布链上的版本、dex 身份、文档与 release 正文必须一致。
#
# 全部从 module.prop + assets/main.dex 动态派生，本测试不写死当前版本/哈希/大小。
# 校验：
#   1) module.prop：version 格式与 versionCode 规则一致（与 tools/build.sh 相同规则）
#   2) update.json ↔ module.prop：version / versionCode / zipUrl（release tag）/ changelog URL
#   3) assets/main.dex 的 sha256/大小与 scripts/si-patch.sh、tools/build.sh、tools/si-diag.sh
#      中的常量一致；tools/patch.test.sh 必须从资产动态派生（不再硬编码当前哈希/大小）
#   4) README.md 含当前 version、dex 完整 sha 与大小；CHANGELOG.md 含当前版本段与完整 sha
#   5) docs/release-notes/<tag>.md 存在、含 ^## 修复 且至少一条非空 “- ” 条目
#      （tag 规则与 build.sh 一致：x.y.0 的两段 tag 用 vX.Y.md；保证 CI 的 Release
#      正文能通过门禁，NEW-REL-05）
#   6) docs/delivery-notes.md 保留 __ZIP_SHA__/__ZIP_SIZE__ 占位（交付阶段回填；
#      已回填时只提示不算失败，避免交付后测试反而变红）
#
# 任何一项失败都会指出应修改的文件。
# 用法：sh tools/release-consistency.test.sh
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
sha_of() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
size_of() { wc -c < "$1" 2>/dev/null | tr -d '[:space:]'; }
prop_get() { sed -n "s/^$1=//p" module.prop 2>/dev/null | head -1; }
need() {   # $1=文件 $2=必须出现的文本 $3=描述
  if [ -n "$2" ] && grep -Fq -- "$2" "$1" 2>/dev/null; then
    ok "$1：$3"
  else
    bad "$1 校验失败：$3（应改 $1）"
  fi
}
diag_label() {  # $1=dex 大小 $2=dex sha $3=期望 state 标签 $4=描述
  if grep -Eq "^[[:space:]]*$1:$2\)[[:space:]]*echo[[:space:]]+[\"']state=$3[\"']" \
     tools/si-diag.sh 2>/dev/null; then
    ok "tools/si-diag.sh：$4"
  else
    bad "tools/si-diag.sh 的 $1:$2 未标为 state=$3（应改 tools/si-diag.sh）"
  fi
}

# ---------- 0) module.prop：version 格式 + versionCode 规则 ----------
if [ ! -f module.prop ]; then
  bad "缺少 module.prop"
  echo
  echo "release-consistency.test: FAIL"
  exit 1
fi
V=$(prop_get version)
VC=$(prop_get versionCode)
VER=${V#v}
VER_OK=1
case "$VER" in
  ''|.*|*.|*..*|*[!0-9.]*) VER_OK=0 ;;
esac
case "$VER" in *.*) ;; *) VER_OK=0 ;; esac
VER_MAJOR=${VER%%.*}
VER_REST=${VER#*.}
case "$VER_REST" in
  *.*) VER_MINOR=${VER_REST%%.*}; VER_TAIL=${VER_REST#*.} ;;
  *)   VER_MINOR=$VER_REST; VER_TAIL= ;;
esac
case "$VER_TAIL" in
  '')  VER_PATCH=; VER_MICRO= ;;
  *.*) VER_PATCH=${VER_TAIL%%.*}; VER_MICRO=${VER_TAIL#*.} ;;
  *)   VER_PATCH=$VER_TAIL; VER_MICRO= ;;
esac
if [ "$VER_OK" = 1 ]; then
  for _p in "$VER_MAJOR" "$VER_MINOR" "$VER_PATCH" "$VER_MICRO"; do
    case "$_p" in
      '') continue ;;
      *[!0-9]*) VER_OK=0 ;;
    esac
  done
fi
if [ "$VER_OK" = 1 ]; then
  case "$VER_MICRO" in *.*) VER_OK=0 ;; esac
  if [ "$VER_OK" = 1 ] && [ "$VER_MINOR" -le 9 ] \
     && { [ -z "$VER_PATCH" ] || [ "$VER_PATCH" -le 9 ]; } \
     && { [ -z "$VER_MICRO" ] || [ "$VER_MICRO" -le 9 ]; }; then
    _VMA=$VER_MAJOR; _VMI=$VER_MINOR
    _VPA=${VER_PATCH:-0}; _VMC=${VER_MICRO:-0}
    if [ -n "$VER_MICRO" ]; then
      VC_EXPECT=$((_VMA * 1000 + _VMI * 100 + _VPA * 10 + _VMC))
    elif [ -z "$VER_PATCH" ] || [ "$_VMA" -ge 2 ]; then
      VC_EXPECT=$((_VMA * 1000 + _VMI * 100))
      [ -z "$VER_PATCH" ] || VC_EXPECT=$((VC_EXPECT + _VPA * 10))
    else
      VC_EXPECT=$((_VMA * 100 + _VMI * 10 + _VPA))
    fi
    # 与 tools/build.sh 的 V_TAG 规则一致：patch/micro 缺省或为 0 → 两段 tag，否则完整 version。
    if { [ -z "$VER_PATCH" ] || [ "$VER_PATCH" = 0 ]; } \
       && { [ -z "$VER_MICRO" ] || [ "$VER_MICRO" = 0 ]; }; then
      TAG=v$VER_MAJOR.$VER_MINOR
    else
      TAG=$V
    fi
  else
    VER_OK=0
  fi
fi
if [ "$VER_OK" != 1 ]; then
  bad "module.prop version 非法或不符合 versionCode 规则：[$V]（应改 module.prop）"
  VC_EXPECT=invalid
  TAG=
else
  ok "module.prop version 合法：$V（发布 tag $TAG）"
fi
if [ "$VC" = "$VC_EXPECT" ]; then
  ok "module.prop versionCode 与 version 一致（$V ↔ $VC）"
else
  bad "module.prop versionCode 与 version 不一致：$V 应为 $VC_EXPECT，实际 [$VC]（应改 module.prop）"
fi

# ---------- 1) 仓库 URL 与 update.json ----------
# 仓库 URL 从 module.prop 的 updateJson 派生（单一来源，不在这里写死仓库名）。
UJ=$(prop_get updateJson)
REPO=
case "$UJ" in
  https://*/raw/main/update.json) REPO=${UJ%/raw/main/update.json} ;;
  *) bad "module.prop updateJson 应指向 https://<repo>/raw/main/update.json：[$UJ]（应改 module.prop）" ;;
esac
if [ ! -f update.json ]; then
  bad "缺少 update.json（应新增/修复 update.json）"
elif [ -n "$REPO" ] && [ "$VER_OK" = 1 ]; then
  need update.json "\"version\": \"$V\"" "version 与 module.prop 一致（$V）"
  need update.json "\"versionCode\": $VC" "versionCode 与 module.prop 一致（$VC）"
  need update.json "\"zipUrl\": \"$REPO/releases/download/$TAG/si-mount-fix.zip\"" \
    "zipUrl 指向 release tag $TAG（/releases/download/$TAG/si-mount-fix.zip）"
  need update.json "\"changelog\": \"$REPO/raw/main/CHANGELOG.md\"" "changelog 指向 main/CHANGELOG.md"
fi

# ---------- 2) assets/main.dex ↔ 各脚本常量 ----------
DEX=assets/main.dex
DEX_SHA=
DEX_SIZE=
if [ ! -f "$DEX" ]; then
  bad "缺少 $DEX（发布资产，不可缺失）"
else
  DEX_SHA=$(sha_of "$DEX")
  DEX_SIZE=$(size_of "$DEX")
  if [ -n "$DEX_SHA" ] && [ "${#DEX_SHA}" = 64 ]; then
    ok "assets/main.dex sha256 可读（$DEX_SHA）"
  else
    DEX_SHA=
    bad "无法计算 assets/main.dex 的 sha256（需要 sha256sum）"
  fi
  case "$DEX_SIZE" in
    ''|*[!0-9]*) DEX_SIZE=; bad "无法读取 assets/main.dex 大小" ;;
    *) ok "assets/main.dex 大小 ${DEX_SIZE} B" ;;
  esac
fi
if [ -n "$DEX_SHA" ] && [ -n "$DEX_SIZE" ]; then
  if grep -Eq "^PATCH_SHA=$DEX_SHA$" scripts/si-patch.sh 2>/dev/null \
     && grep -Eq "^PATCH_SIZE=$DEX_SIZE$" scripts/si-patch.sh 2>/dev/null; then
    ok "scripts/si-patch.sh 的 PATCH_SHA/PATCH_SIZE 与 assets/main.dex 一致"
  else
    bad "scripts/si-patch.sh 的 PATCH_SHA/PATCH_SIZE 与 assets/main.dex 不一致（应改 scripts/si-patch.sh）"
  fi
  if grep -Eq "^PATCH_SHA=$DEX_SHA$" tools/build.sh 2>/dev/null \
     && grep -Eq "^PATCH_SIZE_EXPECT=$DEX_SIZE$" tools/build.sh 2>/dev/null; then
    ok "tools/build.sh 的 PATCH_SHA/PATCH_SIZE_EXPECT 与 assets/main.dex 一致"
  else
    bad "tools/build.sh 的 PATCH_SHA/PATCH_SIZE_EXPECT 与 assets/main.dex 不一致（应改 tools/build.sh）"
  fi
  if grep -Fq "$DEX_SIZE:$DEX_SHA" tools/si-diag.sh 2>/dev/null; then
    ok "tools/si-diag.sh 的 dex 大小:sha 映射与 assets/main.dex 一致"
  else
    bad "tools/si-diag.sh 缺少 ${DEX_SIZE}:${DEX_SHA} 映射（应改 tools/si-diag.sh）"
  fi
  diag_label "$DEX_SIZE" "$DEX_SHA" v2.2.5-patched \
    "当前 dex（${DEX_SIZE}:${DEX_SHA}）的标签是 v2.2.5-patched（C15）"
fi
# C15：旧链身份与状态标签单独钉住，防止映射存在但标签被写反/互换。
diag_label 101308 791d8433bf606a2e2ac3adf5efc0736bd26db8def78f6d64af99ed71049a56d1 \
  v2.2.3/v2.2.4-patched "旧链（101308:791d8433…）的标签是 v2.2.3/v2.2.4-patched（C15）"
if grep -Fq 'sha_of "$ASSET_REAL"' tools/patch.test.sh 2>/dev/null \
   && grep -Fq 'size_of "$ASSET_REAL"' tools/patch.test.sh 2>/dev/null; then
  ok "tools/patch.test.sh 从 assets/main.dex 动态派生 sha/大小（C01/C18）"
else
  bad "tools/patch.test.sh 未从 assets/main.dex 动态派生 sha/大小（应改 tools/patch.test.sh）"
fi
if grep -Eq '^PATCH_SHA_EXPECT=[0-9a-f]|^PATCH_SIZE_EXPECT=[0-9]' tools/patch.test.sh 2>/dev/null; then
  bad "tools/patch.test.sh 仍硬编码 PATCH_SHA_EXPECT/PATCH_SIZE_EXPECT（应改为动态派生）"
else
  ok "tools/patch.test.sh 没有硬编码当前 dex 常量"
fi

# ---------- 3) README.md / CHANGELOG.md ----------
DEX_SIZE_COMMA=$(printf '%s\n' "$DEX_SIZE" | sed 's/\([0-9]\)\([0-9]\{3\}\)$/\1,\2/')
if [ ! -f README.md ]; then
  bad "缺少 README.md"
elif [ "$VER_OK" = 1 ] && [ -n "$DEX_SHA" ] && [ -n "$DEX_SIZE_COMMA" ]; then
  need README.md "$V" "当前版本 $V"
  need README.md "versionCode $VC" "当前 versionCode $VC"
  need README.md "$DEX_SHA" "当前 dex 完整 sha256"
  need README.md "$DEX_SIZE_COMMA" "当前 dex 大小 ${DEX_SIZE_COMMA} B"
fi
if [ ! -f CHANGELOG.md ]; then
  bad "缺少 CHANGELOG.md"
elif [ "$VER_OK" = 1 ]; then
  need CHANGELOG.md "## $V（versionCode $VC）" "当前版本段“## $V（versionCode $VC）”"
  need CHANGELOG.md "$DEX_SHA" "当前 dex 完整 sha256"
fi

# ---------- 4) docs/release-notes/<tag>.md（Release 正文）----------
# CI 按发布 tag 读取 docs/release-notes/<tag>.md（.github/workflows/ci.yml 的
# prepare release body），tag 规则与 build.sh 的 V_TAG 一致：patch/micro 缺省或为 0
# 时是两段 tag（如 v2.3.0 → v2.3），此时文件就是 docs/release-notes/vX.Y.md。
if [ -n "$TAG" ]; then
  NOTES=docs/release-notes/$TAG.md
  if [ ! -f "$NOTES" ]; then
    bad "缺少 $NOTES（CI 按发布 tag 读取该文件；应新增 $NOTES）"
  else
    if grep -q '^## 修复' "$NOTES" 2>/dev/null; then
      ok "$NOTES 含“## 修复”段"
    else
      bad "$NOTES 缺少“## 修复”段（应改 $NOTES）"
    fi
    if awk '
      BEGIN { insec = 0; found = 0 }
      /^## 修复/ { insec = 1; next }
      insec && /^## / { exit }
      insec && /^- +[^[:space:]]/ { found = 1 }
      END { exit(found ? 0 : 1) }
    ' "$NOTES" 2>/dev/null; then
      ok "$NOTES 的“## 修复”段至少一条非空“- ”条目（Release 正文可过门禁）"
    else
      bad "$NOTES 的“## 修复”段没有非空“- ”条目（Release 正文会被 CI 拒绝；应改 $NOTES）"
    fi
  fi
fi

# ---------- 5) docs/delivery-notes.md 的 zip 占位符 ----------
DN=docs/delivery-notes.md
if [ ! -f "$DN" ]; then
  bad "缺少 $DN（交付说明，应新增 $DN）"
elif grep -q '__ZIP_SHA__' "$DN" 2>/dev/null && grep -q '__ZIP_SIZE__' "$DN" 2>/dev/null; then
  ok "$DN 保留 __ZIP_SHA__/__ZIP_SIZE__ 占位（交付阶段由 Lead 回填）"
elif grep -q '__ZIP_SHA__' "$DN" 2>/dev/null || grep -q '__ZIP_SIZE__' "$DN" 2>/dev/null; then
  bad "$DN 的 __ZIP_SHA__/__ZIP_SIZE__ 占位不完整（应二者同时保留或同时回填）"
else
  echo "  note $DN 没有 __ZIP_*__ 占位（视为交付阶段已回填，不判失败）"
fi

echo
[ "$fail" = 0 ] && { echo "release-consistency.test: PASS"; exit 0; }
echo "release-consistency.test: FAIL"; exit 1

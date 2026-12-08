#!/system/bin/sh
# 运行全部测试：动态发现 tools/*.test.sh（新增测试不用改这里）。
#
# 用法：
#   sh tools/run-tests.sh                 # 全部
#   SKIP_SLOW=1 sh tools/run-tests.sh     # 跳过慢测试（pipebusy 约 30 秒）
#   sh tools/run-tests.sh fusewait blind  # 只跑指定测试
#
# 环境：
#   SI_TEST_SH     测试与待测脚本使用的 shell（默认 /system/bin/sh，缺失回退 mksh/sh）
#   TMPDIR         临时目录（Android 上 /tmp 不可写，需设为 /data/local/tmp 之类）
#   SKIP_SLOW=1    跳过慢测试
#   SI_MIN_TESTS   最少测试数（C27，默认 24；只在跑全量时检查）
#   SI_TEST_TIMEOUT 单个测试超时秒数（C27，默认 600；有 timeout 命令时生效）
# 退出码：0 全部通过（SKIP_SLOW 时只代表跑过的都通过）；1 有失败/测试数不足/超时。
case "$0" in */*) D=${0%/*};; *) D=.;; esac
cd "$D/.." 2>/dev/null || exit 1

# 测试解释器可移植：默认 Android 的 /system/bin/sh；不存在或不可执行时回退
# mksh → sh（用 `-c :` 真跑一次，避免把设备节点之类当成 shell）。
TEST_SH=${SI_TEST_SH:-/system/bin/sh}
if ! { command -v "$TEST_SH" >/dev/null 2>&1 && "$TEST_SH" -c ':' >/dev/null 2>&1; }; then
  TEST_SH=$(command -v mksh 2>/dev/null)
fi
if [ -z "$TEST_SH" ] || ! { command -v "$TEST_SH" >/dev/null 2>&1 && "$TEST_SH" -c ':' >/dev/null 2>&1; }; then
  TEST_SH=$(command -v sh 2>/dev/null)
fi
if [ -z "$TEST_SH" ] || ! { command -v "$TEST_SH" >/dev/null 2>&1 && "$TEST_SH" -c ':' >/dev/null 2>&1; }; then
  echo "找不到可用的 sh（可用 SI_TEST_SH=... 指定）"; exit 1
fi

# 慢测试（按测试名）：SKIP_SLOW=1 时跳过，并在结尾明确说“不是全量”。
SLOW_TESTS="pipebusy"
is_slow() {
  case " $SLOW_TESTS " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# C27：最少测试数（防止测试文件被误删后静默变绿）+ 单测超时保护。
MIN_TESTS=${SI_MIN_TESTS:-24}
TEST_TIMEOUT=${SI_TEST_TIMEOUT:-600}
case "$MIN_TESTS" in
  ''|*[!0-9]*) echo "SI_MIN_TESTS 必须是数字：[$MIN_TESTS]" >&2; exit 1 ;;
esac
case "$TEST_TIMEOUT" in
  ''|*[!0-9]*) echo "SI_TEST_TIMEOUT 必须是数字：[$TEST_TIMEOUT]" >&2; exit 1 ;;
esac
TIMEOUT_BIN=$(command -v timeout 2>/dev/null || true)
if [ -z "$TIMEOUT_BIN" ]; then
  # 没有 timeout 命令时降级：只告警，不阻断（Android 极简环境可能没有）。
  echo "WARN 没找到 timeout 命令：单个测试无超时保护（C27 降级为告警）" >&2
fi

ONLY="$*"
discovered=0
for f in tools/*.test.sh; do
  [ -f "$f" ] || continue
  discovered=$((discovered + 1))
done
# 过滤运行（只跑指定测试）时不做最少测试数检查，否则 `run-tests.sh patch` 必然误报。
if [ -z "$ONLY" ] && [ "$discovered" -lt "$MIN_TESTS" ]; then
  echo "测试数不足：发现 $discovered 个 tools/*.test.sh，至少需要 $MIN_TESTS（可用 SI_MIN_TESTS 覆盖）" >&2
  echo "tests: FAIL"
  exit 1
fi

ran=0; failed=""; skipped=""
start=$(date +%s)

for f in tools/*.test.sh; do
  [ -f "$f" ] || continue
  name=${f##*/}
  name=${name%.test.sh}
  if [ -n "$ONLY" ]; then
    case " $ONLY " in
      *" $name "*) ;;
      *) continue ;;
    esac
  fi
  if [ "$SKIP_SLOW" = 1 ] && is_slow "$name"; then
    echo "== $name（SKIP_SLOW=1，跳过）"
    skipped="$skipped $name"
    continue
  fi
  echo "== $name"
  ran=$((ran + 1))
  if [ -n "$TIMEOUT_BIN" ]; then
    "$TIMEOUT_BIN" "$TEST_TIMEOUT" "$TEST_SH" "$f"
    rc=$?
  else
    "$TEST_SH" "$f"
    rc=$?
  fi
  if [ "$rc" = 0 ]; then
    :
  elif [ "$rc" = 124 ]; then
    echo "TIME $name 超过 ${TEST_TIMEOUT}s 被终止（可用 SI_TEST_TIMEOUT 调整）" >&2
    failed="$failed $name(timeout=${TEST_TIMEOUT}s)"
  else
    failed="$failed $name(rc=$rc)"
  fi
done

if [ "$ran" -eq 0 ]; then
  echo "没有可运行的测试（tools/*.test.sh；过滤条件：${ONLY:-无}）" >&2
  exit 1
fi

end=$(date +%s)
echo
echo "跑了 $ran 个测试，用时 $((end - start))s"
if [ -n "$failed" ]; then
  echo "failed:$failed"
  echo "tests: FAIL"
  exit 1
fi
if [ -n "$skipped" ]; then
  echo "skipped:$skipped（慢测试未跑，不是全量结果）"
  echo "selected tests: PASS"
  exit 0
fi
echo "all tests: PASS"
exit 0

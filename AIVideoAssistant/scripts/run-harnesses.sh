#!/usr/bin/env bash
#
# 编译并运行回归 harness
#
# 用法:
#   ./scripts/run-harnesses.sh                 编译 + 跑全部断言套件
#   ./scripts/run-harnesses.sh --no-build      跳过编译，直接跑（改完 harness 才要重编）
#   ./scripts/run-harnesses.sh --only denoise  只跑某几套（可重复，也认逗号分隔）
#   ./scripts/run-harnesses.sh --shots         跑截图套件（要图形界面，CI 里别开）
#   ./scripts/run-harnesses.sh --list          列出所有套件
#
# 环境变量:
#   JOBS=3        同时编译几个套件（默认 2。编译是 CPU 密集的，开太多反而慢）
#   TIMEOUT=600   单个套件的超时秒数（onboard 单独跑约 2 分钟，
#                 四路并行时会被别的套件抢资源拖到 4 分钟以上）
#
# 为什么每套都要重编一遍全部 Sources：
#   这些 harness 是「Sources + 一个 main.swift」一起喂给 swiftc 的，跟 app 在同一个
#   模块里，所以能直接摸到内部类型。好处是不用给任何东西加 public；代价是改一行
#   Sources 就得全量重编（~20 分钟）。日常只跑不改的时候用 --no-build。
#
# 产物、日志、素材都在 /tmp/aiva-harness 与 /tmp/aiva-pip/<套件> 下，
# 两个目录都可以随时删掉重来。
#

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="${AIVA_HARNESS_OUT:-/tmp/aiva-harness}"
JOBS="${JOBS:-2}"
TIMEOUT="${TIMEOUT:-600}"

MODE="checks"
DO_BUILD=1
LIST=0

# macOS 自带没有 coreutils 的 timeout，装了才有；没有就直接跑（harness 一般几十秒）
TIMEOUT_BIN=""
if command -v timeout >/dev/null 2>&1; then
  TIMEOUT_BIN="timeout"
elif command -v gtimeout >/dev/null 2>&1; then
  TIMEOUT_BIN="gtimeout"
fi
ONLY=()

while [ $# -gt 0 ]; do
  case "$1" in
    --no-build) DO_BUILD=0 ;;
    --shots) MODE="shots" ;;
    --checks) MODE="checks" ;;
    --list) LIST=1 ;;
    --only)
      shift
      [ $# -gt 0 ] || { echo "!! --only 后面要跟套件名"; exit 2; }
      IFS=',' read -r -a parts <<< "$1"
      for p in "${parts[@]}"; do ONLY+=("$p"); done
      ;;
    -h|--help)
      sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "!! 不认识的参数: $1"; exit 2 ;;
  esac
  shift
done

HARNESS_DIR="$ROOT/Harnesses/$MODE"
[ -d "$HARNESS_DIR" ] || { echo "!! 没有 $HARNESS_DIR"; exit 1; }

ALL=()
for d in "$HARNESS_DIR"/*/; do
  [ -f "$d/main.swift" ] || continue
  ALL+=("$(basename "$d")")
done

if [ "$LIST" = "1" ]; then
  echo "$MODE: ${#ALL[@]} 套"
  printf '  %s\n' "${ALL[@]}"
  exit 0
fi

# 挑出这次要跑的
SUITES=()
if [ ${#ONLY[@]} -gt 0 ]; then
  for want in "${ONLY[@]}"; do
    found=0
    for s in "${ALL[@]}"; do
      [ "$s" = "$want" ] && found=1
    done
    if [ "$found" = "1" ]; then
      SUITES+=("$want")
    else
      echo "!! 没有这套：$want"
      exit 2
    fi
  done
else
  SUITES=("${ALL[@]}")
fi

mkdir -p "$OUT/bin" "$OUT/logs"
for s in "${SUITES[@]}"; do mkdir -p "/tmp/aiva-pip/$s"; done

# ---------------------------------------------------------------- 编译

BIN_PATH="$(swift build --disable-sandbox --show-bin-path 2>/dev/null)"
if [ -z "$BIN_PATH" ] || [ ! -d "$BIN_PATH" ]; then
  echo "!! 先跑一次 swift build（拿不到 bin path）"
  exit 1
fi
MODULES="$BIN_PATH/Modules"
FRAMEWORKS=(-framework AppKit -framework AVFoundation -framework CoreImage
            -framework CoreText -framework UniformTypeIdentifiers)

find Sources -name '*.swift' ! -name 'AIVideoAssistantApp.swift' | sort > "$OUT/files.txt"
OBJS=()
shopt -s nullglob
for o in "$BIN_PATH"/Alamofire.build/*.o "$BIN_PATH"/KeychainAccess.build/*.o; do
  OBJS+=("$o")
done
shopt -u nullglob
if [ ${#OBJS[@]} -eq 0 ]; then
  echo "!! 找不到 Alamofire / KeychainAccess 的 .o，先跑 swift build"
  exit 1
fi

compile_one() {
  local suite="$1"
  local src="$HARNESS_DIR/$suite/main.swift"
  local log="$OUT/logs/build-$suite.log"
  if swiftc -o "$OUT/bin/$suite" \
      $(cat "$OUT/files.txt") "$src" \
      -I "$MODULES" "${OBJS[@]}" "${FRAMEWORKS[@]}" > "$log" 2>&1; then
    echo "  ok   $suite"
  else
    echo "  FAIL $suite"
    grep "error:" "$log" | head -3 | sed 's/^/       /'
  fi
}

if [ "$DO_BUILD" = "1" ]; then
  echo "==> 编译 ${#SUITES[@]} 套 (jobs=$JOBS)"
  START=$(date +%s)
  for s in "${SUITES[@]}"; do
    compile_one "$s" &
    while [ "$(jobs -rp | wc -l | tr -d ' ')" -ge "$JOBS" ]; do sleep 0.3; done
  done
  wait
  echo "==> 编译用了 $(( $(date +%s) - START )) 秒"
fi

# ---------------------------------------------------------------- 运行

PROJ="$HOME/Library/Application Support/AIVideoAssistant/Projects"
BACKUP="$OUT/projects-backup"
# 把 harness 的项目目录整个指到临时目录：不然 AppState 的自动保存会把测试片段
# 写进用户真实项目里（跑一半被打断时连还原都来不及）
export AIVA_PROJECT_DIR="$OUT/projects"
mkdir -p "$AIVA_PROJECT_DIR"
if [ -d "$PROJ" ]; then
  rm -rf "$BACKUP"
  cp -R "$PROJ" "$BACKUP" 2>/dev/null
fi
restore_projects() {
  # 兜底：万一有 harness 绕过 AIVA_PROJECT_DIR 直接写真实目录，也把它改回来。
  # 内容没变就不碰（别白白改掉用户项目文件的时间戳）；也不删目录 ——
  # 沙箱会拦 file-delete，删不掉还会刷一堆报错
  [ -d "$BACKUP" ] || return
  diff -rq "$BACKUP" "$PROJ" >/dev/null 2>&1 && return
  cp -Rf "$BACKUP"/. "$PROJ"/ 2>/dev/null
}
trap restore_projects EXIT

echo "==> 运行"
FAILED=()
TOTAL=0
for s in "${SUITES[@]}"; do
  if [ ! -x "$OUT/bin/$s" ]; then
    echo "  SKIP ${s}（没有编出来）"
    FAILED+=("$s")
    continue
  fi
  log="$OUT/logs/run-$s.log"
  # app 自己的日志要单独放一个目录：有几套 harness 会去 AIVA_LOG_DIR 里找
  # 「第一个 .log」来断言日志内容，和脚本自己的 run-*.log 混在一起就挑错了
  applogs="$OUT/applogs/$s"
  rm -rf "$applogs"; mkdir -p "$applogs"
  if [ -n "$TIMEOUT_BIN" ]; then
    AIVA_LOG_DIR="$applogs" "$TIMEOUT_BIN" "$TIMEOUT" "$OUT/bin/$s" > "$log" 2>&1
  else
    AIVA_LOG_DIR="$applogs" "$OUT/bin/$s" > "$log" 2>&1
  fi
  rc=$?
  n=$(grep -oE "结果：[0-9]+ 通过" "$log" | tail -1 | grep -oE "[0-9]+")
  [ -z "$n" ] && n=$(grep -oE "通过 [0-9]+ 条" "$log" | tail -1 | grep -oE "[0-9]+")
  [ -z "$n" ] && n=$(grep -oE "通过 [0-9]+ /" "$log" | tail -1 | grep -oE "[0-9]+")
  [ -z "$n" ] && n=0
  TOTAL=$((TOTAL + n))
  if [ "$rc" = "0" ]; then
    printf "  %-20s %4s 条\n" "$s" "$n"
  else
    printf "  %-20s %4s 条  ❌ rc=%s\n" "$s" "$n" "$rc"
    grep -E "❌" "$log" | head -4 | sed 's/^/       /'
    FAILED+=("$s")
  fi
done

echo ""
if [ ${#FAILED[@]} -eq 0 ]; then
  echo "✅ ${#SUITES[@]} 套全过 · 合计 $TOTAL 条断言"
  exit 0
else
  echo "❌ ${#FAILED[@]} 套失败：${FAILED[*]}"
  echo "   日志在 $OUT/logs/"
  exit 1
fi

#!/usr/bin/env bash
# run_sustain_ub_ab.sh — 对照二·实验3：持续生成稳定性（1K tier 输入 + 1024 tokens），ubatch 512 vs 128。
# 顺序：2B B→O，4B O→B（B=ub512 / O=ub128）；监控每 3s 采 temp/freq/load/memavail。
#
# 依赖（包内相对路径）：run/phase1_run.py、run/memcap.sh。
# 可覆盖的环境变量：
#   MODEL_DIR      GGUF 目录（默认 <包根>/models/gguf）
#   INPUT_DIR      输入语料目录（默认 <包根>/test_data；另会尝试 tests/ 与 testset/）
#   SUSTAIN_PROMPT 直接指定输入文件（默认 $INPUT_DIR/phase1_sustain.txt）
#   OUT / RAWDIR / MONDIR 产物与监控日志路径（默认 <包根>/results/final_ub128/...）
#   PYTHON（默认 python3）、PHASE1_RUN、LLAMA_COMPLETION_BIN
# 退出码：任一测量 rc≠0 或缺少依赖时为 1。
set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd)

MODEL_DIR=${MODEL_DIR:-$ROOT/models/gguf}
INPUT_DIR=${INPUT_DIR:-$ROOT/test_data}
PYTHON=${PYTHON:-python3}
PHASE1_RUN=${PHASE1_RUN:-$SCRIPT_DIR/phase1_run.py}
LLAMA_COMPLETION_BIN=${LLAMA_COMPLETION_BIN:-}


IN=${SUSTAIN_PROMPT:-}
if [ -z "$IN" ]; then
    for c in "$INPUT_DIR/phase1_sustain.txt" "$ROOT/test_data/tests/phase1_sustain.txt" \
             "$ROOT/tests/phase1_sustain.txt" "$ROOT/testset/phase1_sustain.txt"; do
        if [ -f "$c" ]; then IN=$c; break; fi
    done
    IN=${IN:-$INPUT_DIR/phase1_sustain.txt}
fi
OUT=${OUT:-$ROOT/results/final_ub128/sustained_decode/sustain.jsonl}
RAWDIR=${RAWDIR:-$ROOT/results/final_ub128/raw}
MONDIR=${MONDIR:-$ROOT/results/final_ub128/sustained_decode}

SHA2B=41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b
SHA4B=78d70f6367fc65b468a2fa182a3794a42890342a92363d1068e72196004aa9d7

usage() {
    cat <<'EOF'
用法: bash scripts/run/run_sustain_ub_ab.sh
实验3：1K tier 输入 + -n 1024 --ignore-eos，顺序 2B B→O、4B O→B；每 3s 采样 temp/freq/load/memavail。
依赖: run/phase1_run.py、run/memcap.sh；默认 llama-completion 取 /usr/bin/llama-completion。
可覆盖环境变量: MODEL_DIR INPUT_DIR SUSTAIN_PROMPT OUT RAWDIR MONDIR PYTHON PHASE1_RUN LLAMA_COMPLETION_BIN
EOF
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

case "${1:-}" in
    -h | --help) usage; exit 0 ;;
    "") ;;
    *) die "未知参数：$1（--help 查看帮助）" ;;
esac

command -v "$PYTHON" >/dev/null 2>&1 || die "缺少 $PYTHON"
[ -f "$PHASE1_RUN" ] || die "缺少 $PHASE1_RUN（用 PHASE1_RUN 指定）"
[ -f "$SCRIPT_DIR/memcap.sh" ] || die "缺少 $SCRIPT_DIR/memcap.sh（测量必须有 cgroup 包装）"
[ -f "$IN" ] || die "缺少输入文件 $IN（用 INPUT_DIR 或 SUSTAIN_PROMPT 指定）"
[ -d "$MODEL_DIR" ] || die "模型目录不存在：$MODEL_DIR（用 MODEL_DIR 指定）"
mkdir -p "$(dirname "$OUT")" "$RAWDIR" "$MONDIR" || die "无法创建产物目录"

FAILS=0

monitor() {
    local monfile=$1
    local tz
    tz=$(ls /sys/class/thermal/thermal_zone*/temp 2>/dev/null | head -1)
    while true; do
        local t=NA f=NA l=NA ma=NA
        [ -n "$tz" ] && t=$(cat "$tz" 2>/dev/null)
        f=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
        l=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)
        ma=$(grep MemAvailable /proc/meminfo 2>/dev/null | awk '{print $2}')
        echo "$(date +%s) temp=$t freq=$f load=$l memavail_kb=$ma" >>"$monfile"
        sleep 3
    done
}

run() {
    local model=$1 sha=$2 label=$3 ub=$4
    local -a extra=()
    local monfile="$MONDIR/mon_${label}.log"
    local monpid rc=0
    if [ -n "$LLAMA_COMPLETION_BIN" ]; then extra=(--bin "$LLAMA_COMPLETION_BIN"); fi
    echo "===== $label $(date -Is) ub=$ub ====="
    monitor "$monfile" &
    monpid=$!
    "$PYTHON" "$PHASE1_RUN" --model "$MODEL_DIR/$model.gguf" --input "$IN" \
        --label "$label" --exp sustain --model-sha256 "$sha" \
        --threads 4 --threads-batch 4 --batch 2048 --ubatch "$ub" --fa off --ctk f16 --ctv f16 \
        --ctx 4096 --n-gen 1024 --ignore-eos --seed 42 --reasoning off --repeat-penalty 1.0 \
        --memcap 7G --out "$OUT" --raw-dir "$RAWDIR" "${extra[@]}" || rc=$?
    kill "$monpid" 2>/dev/null
    wait "$monpid" 2>/dev/null
    echo "----- $label rc=$rc -----"
    if [ "$rc" -ne 0 ]; then FAILS=$((FAILS + 1)); fi
}

run ours-2B-Q4_0 "$SHA2B" sustain_2B_B 512
run ours-2B-Q4_0 "$SHA2B" sustain_2B_O 128
run ours-4B-Q4_0 "$SHA4B" sustain_4B_O 128
run ours-4B-Q4_0 "$SHA4B" sustain_4B_B 512
echo "SUSTAIN_DONE $(date -Is) 失败=${FAILS}"
[ "$FAILS" -eq 0 ] || exit 1

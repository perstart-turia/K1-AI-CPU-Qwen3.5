#!/usr/bin/env bash
# run_longctx_ub_ab.sh — 对照二·实验2：最长上下文端点（L 输入 8701 tok，-c 16384，-n 128）的 ubatch 512 vs 128 补测。
# 本次补 2 对（O→B, B→O），使每模型每组 3 次；每对与 run_ttft_ub_ab.sh 的 B/O 定义一致（B=ub512 / O=ub128）。
#
# 依赖（包内相对路径）：run/phase1_run.py、run/memcap.sh。
# 可覆盖的环境变量：
#   MODEL_DIR     GGUF 目录（默认 <包根>/models/gguf）
#   INPUT_DIR     输入语料目录（默认 <包根>/test_data；另会尝试 tests/ 与 testset/）
#   LONGCTX_PROMPT 直接指定 L 输入文件（默认 $INPUT_DIR/phase1_L.txt）
#   OUT / RAWDIR  产物路径（默认 <包根>/results/final_ub128/{long_context/lc_perf.jsonl,raw}）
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


L=${LONGCTX_PROMPT:-}
if [ -z "$L" ]; then
    for c in "$INPUT_DIR/phase1_L.txt" "$ROOT/test_data/tests/phase1_L.txt" \
             "$ROOT/tests/phase1_L.txt" "$ROOT/testset/phase1_L.txt"; do
        if [ -f "$c" ]; then L=$c; break; fi
    done
    L=${L:-$INPUT_DIR/phase1_L.txt}
fi
OUT=${OUT:-$ROOT/results/final_ub128/long_context/lc_perf.jsonl}
RAWDIR=${RAWDIR:-$ROOT/results/final_ub128/raw}

SHA2B=41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b
SHA4B=78d70f6367fc65b468a2fa182a3794a42890342a92363d1068e72196004aa9d7

usage() {
    cat <<'EOF'
用法: bash scripts/run/run_longctx_ub_ab.sh
实验2：L 输入（8701 tok，-c 16384，-n 128，--ignore-eos）的 ubatch 512 vs 128 交替补测 2 对（每模型 3 次）。
依赖: run/phase1_run.py、run/memcap.sh；默认 llama-completion 取 /usr/bin/llama-completion。
可覆盖环境变量: MODEL_DIR INPUT_DIR LONGCTX_PROMPT OUT RAWDIR PYTHON PHASE1_RUN LLAMA_COMPLETION_BIN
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
[ -f "$L" ] || die "缺少输入文件 $L（用 INPUT_DIR 或 LONGCTX_PROMPT 指定）"
[ -d "$MODEL_DIR" ] || die "模型目录不存在：$MODEL_DIR（用 MODEL_DIR 指定）"
mkdir -p "$(dirname "$OUT")" "$RAWDIR" || die "无法创建产物目录"

FAILS=0

run() {
    local model=$1 sha=$2 label=$3 ub=$4
    local -a extra=()
    local rc=0
    if [ -n "$LLAMA_COMPLETION_BIN" ]; then extra=(--bin "$LLAMA_COMPLETION_BIN"); fi
    echo "===== $label $(date -Is) ub=$ub ====="
    "$PYTHON" "$PHASE1_RUN" --model "$MODEL_DIR/$model.gguf" --input "$L" \
        --label "$label" --exp longctx --model-sha256 "$sha" \
        --threads 4 --threads-batch 4 --batch 2048 --ubatch "$ub" --fa off --ctk f16 --ctv f16 \
        --ctx 16384 --n-gen 128 --ignore-eos --seed 42 --reasoning off --repeat-penalty 1.0 \
        --memcap 7G --out "$OUT" --raw-dir "$RAWDIR" "${extra[@]}" || rc=$?
    echo "----- $label rc=$rc -----"
    if [ "$rc" -ne 0 ]; then FAILS=$((FAILS + 1)); fi
}

run ours-2B-Q4_0 "$SHA2B" lc_2B_O_r2 128
run ours-2B-Q4_0 "$SHA2B" lc_2B_B_r2 512
run ours-2B-Q4_0 "$SHA2B" lc_2B_B_r3 512
run ours-2B-Q4_0 "$SHA2B" lc_2B_O_r3 128
run ours-4B-Q4_0 "$SHA4B" lc_4B_O_r2 128
run ours-4B-Q4_0 "$SHA4B" lc_4B_B_r2 512
run ours-4B-Q4_0 "$SHA4B" lc_4B_B_r3 512
run ours-4B-Q4_0 "$SHA4B" lc_4B_O_r3 128
echo "LC_CONFIRM_DONE $(date -Is) 失败=${FAILS}"
[ "$FAILS" -eq 0 ] || exit 1

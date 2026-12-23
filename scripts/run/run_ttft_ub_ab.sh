#!/usr/bin/env bash
# run_ttft_ub_ab.sh — 对照二·实验1：真实 TTFT 的 ubatch 512 vs 128 交替复验（S 输入 538 token，-n 128，每模型 3 对）。
#
# 依赖（包内相对路径）：run/phase1_run.py（单次测量原语）、run/memcap.sh（phase1_run.py 自动调用的 7G cgroup 包装）。
# 可覆盖的环境变量：
#   MODEL_DIR    GGUF 目录（默认 <包根>/models/gguf）
#   INPUT_DIR    输入语料目录（默认 <包根>/test_data；另会尝试 test_data/models/gguf/ 与 testset/）
#   TTFT_PROMPT  直接指定 S 输入文件（默认 $INPUT_DIR/ttft_prompt_512.txt）
#   OUT / RAWDIR 产物路径（默认 <包根>/results/final_ub128/{ttft/ttft.jsonl,raw}）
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


S=${TTFT_PROMPT:-}
if [ -z "$S" ]; then
    for c in "$INPUT_DIR/ttft_prompt_512.txt" \
             "$ROOT/test_data/models/gguf/ttft_prompt_512.txt" \
             "$ROOT/testset/ttft_prompt_512.txt"; do
        if [ -f "$c" ]; then S=$c; break; fi
    done
    S=${S:-$INPUT_DIR/ttft_prompt_512.txt}
fi
OUT=${OUT:-$ROOT/results/final_ub128/ttft/ttft.jsonl}
RAWDIR=${RAWDIR:-$ROOT/results/final_ub128/raw}

SHA2B=41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b
SHA4B=78d70f6367fc65b468a2fa182a3794a42890342a92363d1068e72196004aa9d7

usage() {
    cat <<'EOF'
用法: bash scripts/run/run_ttft_ub_ab.sh
实验1：每模型 3 对交替（B→O, O→B, B→O，B=ub512 / O=ub128），共 12 次；S 输入（538 tok），-n 128 固定长度。
依赖: run/phase1_run.py、run/memcap.sh；默认 llama-completion 取 /usr/bin/llama-completion。
可覆盖环境变量: MODEL_DIR INPUT_DIR TTFT_PROMPT OUT RAWDIR PYTHON PHASE1_RUN LLAMA_COMPLETION_BIN
  （如 INPUT_DIR=./testset MODEL_DIR=./models/gguf 即按包根约定路径；跑完结果在 OUT/RAWDIR）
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
[ -f "$S" ] || die "缺少输入文件 $S（用 INPUT_DIR 或 TTFT_PROMPT 指定）"
[ -d "$MODEL_DIR" ] || die "模型目录不存在：$MODEL_DIR（用 MODEL_DIR 指定）"
mkdir -p "$(dirname "$OUT")" "$RAWDIR" || die "无法创建产物目录"

FAILS=0

run() {
    local model=$1 sha=$2 label=$3 ub=$4
    local -a extra=()
    local rc=0
    if [ -n "$LLAMA_COMPLETION_BIN" ]; then extra=(--bin "$LLAMA_COMPLETION_BIN"); fi
    echo "===== $label $(date -Is) ub=$ub ====="
    "$PYTHON" "$PHASE1_RUN" --model "$MODEL_DIR/$model.gguf" --input "$S" \
        --label "$label" --exp ttft --model-sha256 "$sha" \
        --threads 4 --threads-batch 4 --batch 2048 --ubatch "$ub" --fa off --ctk f16 --ctv f16 \
        --ctx 4096 --n-gen 128 --ignore-eos --seed 42 --reasoning off --repeat-penalty 1.0 \
        --memcap 7G --out "$OUT" --raw-dir "$RAWDIR" "${extra[@]}" || rc=$?
    echo "----- $label rc=$rc -----"
    if [ "$rc" -ne 0 ]; then FAILS=$((FAILS + 1)); fi
}


run ours-2B-Q4_0 "$SHA2B" ttft_2B_B_r1 512
run ours-2B-Q4_0 "$SHA2B" ttft_2B_O_r1 128
run ours-2B-Q4_0 "$SHA2B" ttft_2B_O_r2 128
run ours-2B-Q4_0 "$SHA2B" ttft_2B_B_r2 512
run ours-2B-Q4_0 "$SHA2B" ttft_2B_B_r3 512
run ours-2B-Q4_0 "$SHA2B" ttft_2B_O_r3 128

run ours-4B-Q4_0 "$SHA4B" ttft_4B_B_r1 512
run ours-4B-Q4_0 "$SHA4B" ttft_4B_O_r1 128
run ours-4B-Q4_0 "$SHA4B" ttft_4B_O_r2 128
run ours-4B-Q4_0 "$SHA4B" ttft_4B_B_r2 512
run ours-4B-Q4_0 "$SHA4B" ttft_4B_B_r3 512
run ours-4B-Q4_0 "$SHA4B" ttft_4B_O_r3 128
echo "TTFT_DONE $(date -Is) 失败=${FAILS}"
[ "$FAILS" -eq 0 ] || exit 1

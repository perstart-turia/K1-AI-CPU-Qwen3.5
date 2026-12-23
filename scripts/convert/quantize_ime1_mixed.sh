#!/usr/bin/env bash
# =============================================================================
#  quantize_ime1_mixed.sh — K1 (X60 IME1) 硬件感知分层混合量化脚本
# -----------------------------------------------------------------------------
#  原理（基于进迭时空官方 X60 矩阵支持表 + Qwen3.5 架构张量分析）：
#    1) SpacemiT K1 (X60) 的 IME1 仅原生加速 {Q4_0, Q4_1, Q4_K, Q8_0}，
#       不支持 Q6_K / Q3_K / Q2_K。
#    2) 标准 `llama-quantize Q4_0` 会把占 2B 25% / 4B 15% 参数的绑定词表/输出头
#       `token_embd.weight` 保留为 Q6_K（非 IME1），导致每个 decode token 多读
#       131–163 MiB 且跌出 IME1 加速路径。
#    3) 本脚本把 `token_embd.weight` / `output.weight` 显式量化为原生 IME1 `Q4_0`，
#       同时把仅占 ~0.1%（~2 MiB）但对线性注意力状态极其敏感的 Gated DeltaNet
#       门控投影 `ssm_alpha.weight` / `ssm_beta.weight` 保护为原生 IME1 `Q8_0`。
#  实测收益（同板同引擎同 -ub 128）：
#    - 2B: Decode +24.1% (3.32 -> 4.12 t/s), 体积 -11.6%, PPL 15.36 -> 15.74
#    - 4B: Decode +15.1% (1.66 -> 1.91 t/s), 体积 -6.4%,  PPL 12.73 -> 12.86 (+0.97%)
# =============================================================================
set -euo pipefail

usage() {
    cat <<'EOF'
用法：
  bash scripts/convert/quantize_ime1_mixed.sh <INPUT_F16.gguf> <OUTPUT_MIXED.gguf> [THREADS=4]

环境变量：
  LLAMA_QUANTIZE_BIN   llama-quantize 路径（默认按 PATH 或 /usr/bin/llama-quantize）
EOF
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then usage; exit 0; fi
if [[ $# -lt 2 || $# -gt 3 ]]; then usage >&2; exit 64; fi

IN_GGUF=$1
OUT_GGUF=$2
THREADS=${3:-4}
QBIN=${LLAMA_QUANTIZE_BIN:-$(command -v llama-quantize || echo /usr/bin/llama-quantize)}

[[ -x "$QBIN" ]] || { echo "ERROR: llama-quantize 不可执行: $QBIN" >&2; exit 1; }
[[ -r "$IN_GGUF" ]] || { echo "ERROR: 输入文件不可读: $IN_GGUF" >&2; exit 1; }

mkdir -p "$(dirname -- "$OUT_GGUF")"

"$QBIN" \
  --token-embedding-type Q4_0 \
  --output-tensor-type Q4_0 \
  --tensor-type 'ssm_alpha\.weight=q8_0' \
  --tensor-type 'ssm_beta\.weight=q8_0' \
  "$IN_GGUF" "$OUT_GGUF" Q4_0 "$THREADS"

sha256sum "$OUT_GGUF"

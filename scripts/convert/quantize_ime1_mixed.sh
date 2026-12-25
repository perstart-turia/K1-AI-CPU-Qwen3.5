#!/usr/bin/env bash
# K1 IME1 混合量化脚本：将 token_embd/output 量化为 Q4_0，将 ssm_alpha/ssm_beta 保护为 Q8_0。
set -euo pipefail

usage() {
    cat <<'EOF'
用法：
  bash scripts/convert/quantize_ime1_mixed.sh <INPUT_F16.gguf> <OUTPUT_MIXED.gguf> [THREADS]

环境变量：
  LLAMA_QUANTIZE_BIN   指定 llama-quantize 可执行文件路径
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

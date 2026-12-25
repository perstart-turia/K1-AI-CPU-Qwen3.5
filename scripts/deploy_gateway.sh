#!/usr/bin/env bash
# =============================================================================
#  deploy_gateway.sh — 总决赛一键启动：embQ4-gdnQ8 + 双槽 llama-server + K1 调度网关
# -----------------------------------------------------------------------------
#  一条命令在 7 GiB cgroup v2 硬限内拉起：
#    1) 进迭时空官方 llama-server（-np 2 -c 16384 -t 4 -ub 128 -fa off --cache-ram 0）
#    2) 自研 K1 边缘推理调度网关（OpenAI /v1/chat/completions + /k1/stats + 演示页 /）
#  用法：
#    bash scripts/deploy_gateway.sh --model 4b
#    bash scripts/deploy_gateway.sh --model 2b --ngram --port 8090
#    bash scripts/deploy_gateway.sh --model /path/to/ours-4B-embQ4-gdnQ8.gguf --dry-run
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)

MODEL_ARG=${MODEL_ARG:-4b}
QUANT=${QUANT:-embQ4-gdnQ8}
CTX_TOTAL=${CTX_TOTAL:-16384}
SLOTS=${SLOTS:-2}
THREADS=${THREADS:-4}
BATCH=${BATCH:-2048}
UBATCH=${UBATCH:-128}
MEMCAP=${MEMCAP:-7G}
BACKEND_PORT=${BACKEND_PORT:-18080}
GATEWAY_HOST=${GATEWAY_HOST:-0.0.0.0}
GATEWAY_PORT=${GATEWAY_PORT:-8090}
AUTO_CONTINUE=${AUTO_CONTINUE:-1}
ENABLE_NGRAM=${ENABLE_NGRAM:-0}
SERVER_BIN=${SERVER_BIN:-$(command -v llama-server || echo /usr/bin/llama-server)}
MODELS_DIR=${MODELS_DIR:-$ROOT/models/gguf}
DRY_RUN=0

usage() {
    cat <<'EOF'
用法：bash scripts/deploy_gateway.sh [选项]

选项：
  --model {2b|4b|PATH}   模型规格或 GGUF 路径（默认 4b -> ours-4B-embQ4-gdnQ8.gguf）
  --quant NAME           量化后缀（默认 embQ4-gdnQ8；回退 Q4_0）
  --slots N              并行槽位数（默认 2）
  --ctx N                总上下文窗口（默认 16384，即 2 槽各 8192）
  --port N               调度网关监听端口（默认 8090）
  --backend-port N       内部 llama-server 端口（默认 18080）
  --ngram                开启零内存 ngram-simple 投机解码（适合代码/原文提取场景）
  --memcap SIZE          cgroup 内存上限（默认 7G；off 关闭）
  --server-bin PATH      指定 llama-server 路径
  --models-dir DIR       指定模型搜索目录
  --dry-run              仅校验并打印命令，不实际启动
  -h, --help             显示帮助
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --model) MODEL_ARG=${2:?}; shift 2 ;;
        --quant) QUANT=${2:?}; shift 2 ;;
        --slots) SLOTS=${2:?}; shift 2 ;;
        --ctx) CTX_TOTAL=${2:?}; shift 2 ;;
        --port) GATEWAY_PORT=${2:?}; shift 2 ;;
        --backend-port) BACKEND_PORT=${2:?}; shift 2 ;;
        --ngram) ENABLE_NGRAM=1; shift ;;
        --memcap) MEMCAP=${2:?}; shift 2 ;;
        --server-bin) SERVER_BIN=${2:?}; shift 2 ;;
        --models-dir) MODELS_DIR=${2:?}; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数: $1" >&2; usage >&2; exit 64 ;;
    esac
done

case "$MODEL_ARG" in
    2b|2B) MODEL_PATH="$MODELS_DIR/ours-2B-${QUANT}.gguf" ;;
    4b|4B) MODEL_PATH="$MODELS_DIR/ours-4B-${QUANT}.gguf" ;;
    *)     MODEL_PATH="$MODEL_ARG" ;;
esac

SERVER_CMD=(
    "$SERVER_BIN" -m "$MODEL_PATH"
    --host 127.0.0.1 --port "$BACKEND_PORT"
    -c "$CTX_TOTAL" -t "$THREADS" -tb "$THREADS"
    -b "$BATCH" -ub "$UBATCH" -np "$SLOTS"
    -fa off -ctk f16 -ctv f16 --cache-ram 0
)
if [[ "$ENABLE_NGRAM" == "1" ]]; then
    SERVER_CMD+=(--spec-type ngram-simple --spec-ngram-simple-size-n 6 --spec-ngram-simple-size-m 6 --spec-ngram-simple-min-hits 1)
fi

GW_CMD=(
    python3 -m gateway.server
    --host "$GATEWAY_HOST" --port "$GATEWAY_PORT"
    --backend "http://127.0.0.1:${BACKEND_PORT}"
    --slots "$SLOTS" --auto-continue "$AUTO_CONTINUE"
)

echo "[deploy_gateway] MODEL   = $MODEL_PATH"
echo "[deploy_gateway] MEMCAP  = $MEMCAP (swap=0)"
echo "[deploy_gateway] SERVER  = ${SERVER_CMD[*]}"
echo "[deploy_gateway] GATEWAY = ${GW_CMD[*]}"

if [[ "$DRY_RUN" == "1" ]]; then
    exit 0
fi

[[ -x "$SERVER_BIN" ]] || { echo "ERROR: llama-server 不可执行: $SERVER_BIN" >&2; exit 1; }
[[ -r "$MODEL_PATH" ]] || { echo "ERROR: 模型文件不可读: $MODEL_PATH" >&2; exit 1; }

export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"

run_stack() {
    "${SERVER_CMD[@]}" &
    local srv_pid=$!
    trap 'kill "$srv_pid" 2>/dev/null || :; wait "$srv_pid" 2>/dev/null || :' EXIT
    for ((i=0; i<90; i++)); do
        kill -0 "$srv_pid"
        if curl -fs --max-time 2 "http://127.0.0.1:${BACKEND_PORT}/health" >/dev/null; then
            break
        fi
        sleep 2
    done
    exec "${GW_CMD[@]}"
}

if [[ "$MEMCAP" != "off" ]] && command -v systemd-run >/dev/null 2>&1; then
    exec systemd-run --user --wait --pipe -p "MemoryMax=$MEMCAP" -p MemorySwapMax=0 \
        --setenv="PYTHONPATH=$PYTHONPATH" \
        --setenv="LD_LIBRARY_PATH=${LD_LIBRARY_PATH:-}" \
        bash -c '
            set -euo pipefail
            "$@" &
            srv=$!
            trap "kill $srv 2>/dev/null || :; wait $srv 2>/dev/null || :" EXIT
            for i in $(seq 1 90); do
                kill -0 "$srv"
                curl -fs --max-time 2 "http://127.0.0.1:'"$BACKEND_PORT"'/health" >/dev/null && break
                sleep 2
            done
            exec python3 -m gateway.server --host "'"$GATEWAY_HOST"'" --port "'"$GATEWAY_PORT"'" \
                --backend "http://127.0.0.1:'"$BACKEND_PORT"'" --slots "'"$SLOTS"'" --auto-continue "'"$AUTO_CONTINUE"'"
        ' -- "${SERVER_CMD[@]}"
else
    run_stack
fi

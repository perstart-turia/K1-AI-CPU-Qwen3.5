#!/usr/bin/env bash
# End-to-end K1 board integration test:
#   ours-4B-embQ4-gdnQ8.gguf + llama-server (-np 2 -c 16384 -ub 128) + K1 Gateway (port 8090)
#   strictly inside 7 GiB cgroup v2 (MemoryMax=7G, MemorySwapMax=0).
set -euo pipefail
export LC_ALL=C

OUT_DIR=${K1_OPT_OUT:-/home/bianbu/k1-finals/finals_opt_results}
BIN=${K1_RUNTIME_BIN:-/home/bianbu/k1-finals/runtime/usr/bin}
LIB=${K1_RUNTIME_LIB:-/home/bianbu/k1-finals/runtime/usr/lib:/home/bianbu/k1-finals/runtime/usr/lib/riscv64-linux-gnu}
MODEL=${K1_GGUF:-/home/bianbu/k1-finals/models_mixed/ours-4B-embQ4-gdnQ8.gguf}
GW_ROOT=${K1_GW_ROOT:-/home/bianbu/k1-finals}
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

export LD_LIBRARY_PATH="$LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export PYTHONPATH="$GW_ROOT${PYTHONPATH:+:$PYTHONPATH}"
mkdir -p "$OUT_DIR"

p=$(cut -d: -f3 /proc/self/cgroup)
cg="/sys/fs/cgroup$p"
[[ $(<"$cg/memory.max") == 7516192768 && $(<"$cg/memory.swap.max") == 0 ]]

"$BIN/llama-server" -m "$MODEL" --host 127.0.0.1 --port 18080 \
  -c 16384 -t 4 -tb 4 -b 2048 -ub 128 -np 2 -fa off -ctk f16 -ctv f16 --cache-ram 0 \
  > "$OUT_DIR/e2e_llama_server.log" 2>&1 &
srv_pid=$!

python3 -m gateway.server --host 127.0.0.1 --port 8090 --backend http://127.0.0.1:18080 --slots 2 --auto-continue 1 \
  > "$OUT_DIR/e2e_gateway.log" 2>&1 &
gw_pid=$!

trap 'kill "$gw_pid" "$srv_pid" 2>/dev/null || :; wait "$gw_pid" "$srv_pid" 2>/dev/null || :' EXIT

ready=0
for ((i=0; i<90; i++)); do
  kill -0 "$srv_pid"
  kill -0 "$gw_pid"
  if curl -fs --max-time 2 http://127.0.0.1:18080/health >/dev/null && \
     curl -fs --max-time 2 http://127.0.0.1:8090/health >/dev/null; then
    ready=1
    break
  fi
  sleep 2
done
[[ $ready == 1 ]]

python3 -Bu "$SCRIPT_DIR/test_gateway_e2e.py" "$OUT_DIR/gateway_e2e_4b_embQ4_gdnQ8.jsonl"

cat "$cg/memory.peak" > "$OUT_DIR/mem_peak_gateway_e2e.txt"
cat "$cg/memory.events" > "$OUT_DIR/mem_events_gateway_e2e.txt"
printf '[gateway_e2e] peak_bytes=%s\n' "$(cat "$OUT_DIR/mem_peak_gateway_e2e.txt")"

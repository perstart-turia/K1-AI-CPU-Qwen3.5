#!/usr/bin/env bash
# Run incremental 4B multi-slot (-np 2, 8192/slot) prefix-affinity test inside 7 GiB cgroup v2.
set -euo pipefail
export LC_ALL=C

OUT_DIR=${K1_OPT_OUT:?set K1_OPT_OUT}
BIN=${K1_RUNTIME_BIN:-/home/bianbu/k1-finals/runtime/usr/bin}
LIB=${K1_RUNTIME_LIB:-/home/bianbu/k1-finals/runtime/usr/lib:/home/bianbu/k1-finals/runtime/usr/lib/riscv64-linux-gnu}
MODEL=${K1_GGUF:-/home/bianbu/k1-finals/models/ours-4B-Q4_0.gguf}
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

export LD_LIBRARY_PATH="$LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
mkdir -p "$OUT_DIR"

p=$(cut -d: -f3 /proc/self/cgroup)
cg="/sys/fs/cgroup$p"
[[ $(<"$cg/memory.max") == 7516192768 && $(<"$cg/memory.swap.max") == 0 ]]

# -c 16384 -np 2 => 8192 context per slot (identical per-slot window to frozen -np 1 -c 8192!)
"$BIN/llama-server" -m "$MODEL" --host 127.0.0.1 --port 18080 \
  -c 16384 -t 4 -tb 4 -b 2048 -ub 128 -np 2 -fa off -ctk f16 -ctv f16 --cache-ram 0 \
  > "$OUT_DIR/server_np2.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || :; wait "$server" 2>/dev/null || :' EXIT

ready=0
for ((i=0; i<90; i++)); do
  kill -0 "$server"
  if curl -fs --max-time 2 http://127.0.0.1:18080/health >/dev/null; then
    ready=1
    break
  fi
  sleep 2
done
[[ $ready == 1 ]]

python3 -Bu "$SCRIPT_DIR/bench_multislot_mixed_4b.py" "$OUT_DIR/multislot_mixed_4b.jsonl"

cat "$cg/memory.peak" > "$OUT_DIR/mem_peak_np2.txt"
cat "$cg/memory.events" > "$OUT_DIR/mem_events_np2.txt"
printf '[np2] peak_bytes=%s\n' "$(cat "$OUT_DIR/mem_peak_np2.txt")"

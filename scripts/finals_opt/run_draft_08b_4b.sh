#!/usr/bin/env bash
# Run 4B Q4_0 + 0.8B Q4_0 universal draft-model speculative decoding inside 7 GiB cgroup v2.
# Uses the exact same 3 tasks as bench_ngram_4b.py (zero redundant baseline re-runs).
set -euo pipefail
export LC_ALL=C

OUT_DIR=${K1_OPT_OUT:?set K1_OPT_OUT}
BIN=${K1_RUNTIME_BIN:-/home/bianbu/k1-finals/runtime/usr/bin}
LIB=${K1_RUNTIME_LIB:-/home/bianbu/k1-finals/runtime/usr/lib:/home/bianbu/k1-finals/runtime/usr/lib/riscv64-linux-gnu}
MODEL=${K1_GGUF:-/home/bianbu/k1-finals/models/ours-4B-Q4_0.gguf}
DRAFT=${K1_DRAFT_GGUF:-/home/bianbu/k1-finals/models/Qwen3.5-0.8B-Q4_0.gguf}
DRAFT_MAX=${K1_DRAFT_MAX:-6}
ARM=${K1_ARM:-draft-08b-m${DRAFT_MAX}}
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

export LD_LIBRARY_PATH="$LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
mkdir -p "$OUT_DIR"

p=$(cut -d: -f3 /proc/self/cgroup)
cg="/sys/fs/cgroup$p"
[[ $(<"$cg/memory.max") == 7516192768 && $(<"$cg/memory.swap.max") == 0 ]]

"$BIN/llama-server" -m "$MODEL" --host 127.0.0.1 --port 18080 \
  -c 8192 -t 4 -tb 4 -b 2048 -ub 128 -np 1 -fa off -ctk f16 -ctv f16 --cache-ram 0 \
  --spec-type draft-simple \
  --spec-draft-model "$DRAFT" \
  --spec-draft-threads 4 --spec-draft-threads-batch 4 \
  --spec-draft-n-max "$DRAFT_MAX" --spec-draft-n-min 1 --spec-draft-p-min 0.75 \
  > "$OUT_DIR/server_${ARM}.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || :; wait "$server" 2>/dev/null || :' EXIT

ready=0
for ((i=0; i<120; i++)); do
  kill -0 "$server" || { echo "SERVER EXITED EARLY:"; tail -n 30 "$OUT_DIR/server_${ARM}.log"; exit 1; }
  if curl -fs --max-time 2 http://127.0.0.1:18080/health >/dev/null; then
    ready=1
    break
  fi
  sleep 2
done
[[ $ready == 1 ]]

python3 -Bu "$SCRIPT_DIR/bench_ngram_4b.py" "$ARM" "$OUT_DIR/draft_08b_4b_results.jsonl"

cat "$cg/memory.peak" > "$OUT_DIR/mem_peak_${ARM}.txt"
cat "$cg/memory.events" > "$OUT_DIR/mem_events_${ARM}.txt"
printf '[%s] peak_bytes=%s\n' "$ARM" "$(cat "$OUT_DIR/mem_peak_${ARM}.txt")"

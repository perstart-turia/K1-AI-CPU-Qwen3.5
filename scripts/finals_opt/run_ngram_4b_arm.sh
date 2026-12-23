#!/usr/bin/env bash
# Run 4B Q4_0 N-gram speculative decoding A/B inside strict 7 GiB cgroup v2.
set -euo pipefail
export LC_ALL=C

OUT_DIR=${K1_OPT_OUT:?set K1_OPT_OUT}
BIN=${K1_RUNTIME_BIN:-/home/bianbu/k1-finals/runtime/usr/bin}
LIB=${K1_RUNTIME_LIB:-/home/bianbu/k1-finals/runtime/usr/lib:/home/bianbu/k1-finals/runtime/usr/lib/riscv64-linux-gnu}
MODEL=${K1_GGUF:-/home/bianbu/k1-finals/models/ours-4B-Q4_0.gguf}
ARM=${K1_ARM:?set K1_ARM (none|ngram-simple|ngram-map-k4v)}
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

export LD_LIBRARY_PATH="$LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
mkdir -p "$OUT_DIR"

p=$(cut -d: -f3 /proc/self/cgroup)
cg="/sys/fs/cgroup$p"
[[ $(<"$cg/memory.max") == 7516192768 && $(<"$cg/memory.swap.max") == 0 ]]

spec_args=()
case "$ARM" in
  none)
    spec_args=(--spec-type none)
    ;;
  ngram-simple)
    spec_args=(--spec-type ngram-simple --spec-ngram-simple-size-n 6 --spec-ngram-simple-size-m 16 --spec-ngram-simple-min-hits 1)
    ;;
  ngram-map-k4v)
    spec_args=(--spec-type ngram-map-k4v --spec-ngram-map-k4v-size-n 6 --spec-ngram-map-k4v-size-m 16 --spec-ngram-map-k4v-min-hits 1)
    ;;
  *)
    echo "Unknown ARM: $ARM" >&2
    exit 2
    ;;
esac

"$BIN/llama-server" -m "$MODEL" --host 127.0.0.1 --port 18080 \
  -c 8192 -t 4 -tb 4 -b 2048 -ub 128 -np 1 -fa off -ctk f16 -ctv f16 --cache-ram 0 \
  "${spec_args[@]}" > "$OUT_DIR/server_${ARM}.log" 2>&1 &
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

python3 -Bu "$SCRIPT_DIR/bench_ngram_4b.py" "$ARM" "$OUT_DIR/ngram_4b_results.jsonl"

cat "$cg/memory.peak" > "$OUT_DIR/mem_peak_${ARM}.txt"
cat "$cg/memory.events" > "$OUT_DIR/mem_events_${ARM}.txt"
printf '[%s] peak_bytes=%s\n' "$ARM" "$(cat "$OUT_DIR/mem_peak_${ARM}.txt")"

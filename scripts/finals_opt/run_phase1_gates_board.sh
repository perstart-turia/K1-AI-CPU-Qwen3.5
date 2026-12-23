#!/usr/bin/env bash
# Master runner on K1 board:
#   Step 1 : 4B Q4_0 N-gram speculative decoding A/B (none vs ngram-simple vs ngram-map-k4v)
#   Step 2a: 4B Q4_0 Multi-Slot (-np 2) prefix-affinity mixed manual sequences (incremental only)
# Every arm executes inside a fresh cgroup v2 (MemoryMax=7G, MemorySwapMax=0).
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
OUT_DIR=${1:-/home/bianbu/k1-finals/finals_opt_results}
mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR/ngram_4b_results.jsonl"

echo "=== [STEP 1] 4B Q4_0 N-gram Speculative Decoding Gate ==="
for arm in none ngram-simple ngram-map-k4v; do
  echo "--- Running arm: $arm ($(date '+%F %T')) ---"
  systemd-run --user --wait --pipe -p MemoryMax=7G -p MemorySwapMax=0 \
    --setenv="K1_OPT_OUT=$OUT_DIR" \
    --setenv="K1_ARM=$arm" \
    bash "$SCRIPT_DIR/run_ngram_4b_arm.sh"
done

echo "=== [STEP 1 SUMMARY] ==="
python3 - "$OUT_DIR/ngram_4b_results.jsonl" <<'PY'
import json, sys
from collections import defaultdict
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
by_task = defaultdict(dict)
for r in rows:
    by_task[r["task_id"]][r["arm"]] = r
print(f"{'Task':14s} | {'none t/s':>9s} | {'simple t/s':>10s} | {'Δsimple':>8s} | {'eq':>3s} | {'k4v t/s':>9s} | {'Δk4v':>8s} | {'eq':>3s}")
print("-" * 86)
for tid, arms in by_task.items():
    b = arms["none"]
    s = arms["ngram-simple"]
    k = arms["ngram-map-k4v"]
    bt, st, kt = b["predicted_per_second"], s["predicted_per_second"], k["predicted_per_second"]
    ds = 100.0 * (st / bt - 1.0)
    dk = 100.0 * (kt / bt - 1.0)
    print(f"{tid:14s} | {bt:9.3f} | {st:10.3f} | {ds:+7.1f}% | {'Y' if s['text']==b['text'] else 'N':>3s} | {kt:9.3f} | {dk:+7.1f}% | {'Y' if k['text']==b['text'] else 'N':>3s}")
PY

echo "=== [STEP 2a] 4B Q4_0 Multi-Slot (-np 2) Prefix-Affinity Mixed Sequences ==="
systemd-run --user --wait --pipe -p MemoryMax=7G -p MemorySwapMax=0 \
  --setenv="K1_OPT_OUT=$OUT_DIR" \
  bash "$SCRIPT_DIR/run_multislot_mixed_4b.sh"

echo "=== ALL PHASE 1 GATES FINISHED ($(date '+%F %T')) ==="

#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
cd "${K1_GATE_DIR:?请通过 run.sh 启动}"
bin=${K1_RUNTIME_BIN:?}
model=${K1_GGUF:?}
if [[ -n ${K1_RUNTIME_LIB:-} ]]; then
    export LD_LIBRARY_PATH="$K1_RUNTIME_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
[[ -x "$bin/llama-server" && -r "$model" ]]
p=$(cut -d: -f3 /proc/self/cgroup)
cg="/sys/fs/cgroup$p"
[[ $(<"$cg/memory.max") == 7516192768 && $(<"$cg/memory.swap.max") == 0 ]]
if curl -fs --max-time 1 http://127.0.0.1:18080/health >/dev/null; then
    printf 'Port 18080 already has a healthy service\n' >&2
    exit 1
fi
checkpoint_args=()
if [[ -n ${K1_CHECKPOINT_EVERY:-} ]]; then
    checkpoint_args=(--checkpoint-every-n-tokens "$K1_CHECKPOINT_EVERY")
fi
"$bin/llama-server" -m "$model" --host 127.0.0.1 --port 18080 -c 8192 -t 4 -tb 4 -b 2048 -ub 128 -np 1 -fa off -ctk f16 -ctv f16 --cache-ram 0 "${checkpoint_args[@]}" > gate-server.log 2>&1 &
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
rc=0
if [[ ${K1_AB_GROUP:-} == mixed ]]; then
    python3 -Bu finals_mixed_ab.py > mixed-results.jsonl || rc=$?
elif [[ ${K1_AB_GROUP:-} == layout ]]; then
    python3 -Bu finals_layout_ab.py > layout-results.jsonl || rc=$?
elif [[ ${K1_AB_GROUP:-} == update ]]; then
    python3 -Bu finals_update_ab.py > update-results.jsonl || rc=$?
elif [[ ${K1_AB_GROUP:-} == manual ]]; then
    python3 -Bu finals_manual_ab.py > manual-results.jsonl || rc=$?
elif [[ -n ${K1_AB_GROUP:-} ]]; then
    python3 -Bu finals_prefix_ab.py "$K1_AB_GROUP" "$cg/memory.peak" > ab-results.jsonl || rc=$?
else
    python3 -Bu finals_prefix_gate.py > gate-results.jsonl || rc=$?
fi
cat "$cg/memory.peak" > gate-memory-peak.txt
cat "$cg/memory.events" > gate-memory-events.txt
exit "$rc"

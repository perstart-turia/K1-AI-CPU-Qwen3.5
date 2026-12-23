#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf '用法：%s {2B|4B} {1k|3.5k|manual|update|update-cp128|layout|mixed} MODEL.gguf\n' "$0"
}

if [[ ${1:-} == --help && $# == 1 ]]; then usage; exit 0; fi
if [[ $# != 3 ]]; then usage >&2; exit 64; fi
model=$1
case "$model:$2" in
    2B:1k|4B:1k|4B:3.5k|4B:manual|4B:update|4B:update-cp128|4B:layout|4B:mixed) ;;
    *) usage >&2; exit 64 ;;
esac
for tool in realpath systemd-run curl python3; do command -v "$tool" >/dev/null; done
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
gguf=$(realpath -e -- "$3")
bin=$(realpath -e -- "${K1_RUNTIME_BIN:-/usr/bin}")
if [[ ! -f "$gguf" || ! -r "$gguf" || ! -x "$bin/llama-server" ]]; then
    printf '无法读取模型或执行厂商 llama-server。\n' >&2
    exit 66
fi
if [[ $(LC_ALL=C dd if="$gguf" bs=4 count=1 status=none) != GGUF ]]; then
    printf '模型文件不是 GGUF。\n' >&2
    exit 65
fi
group=$2
checkpoint=
if [[ $group == update-cp128 ]]; then group=update; checkpoint=128; fi
results=${K1_RESULTS_DIR:-"$here/../../results/finals_prefix/runs"}
mkdir -p -- "$results"
results=$(cd -- "$results" && pwd -P)
run_dir=$(mktemp -d "$results/$model-$2.XXXXXX")
cp -- "$here"/finals_*.py "$run_dir/"
printf '本轮结果目录：%s\n' "$run_dir"
exec systemd-run --user --wait --pipe -p MemoryMax=7G -p MemorySwapMax=0 \
    --setenv="K1_GATE_DIR=$run_dir" --setenv="K1_AB_GROUP=$group" \
    --setenv="K1_CHECKPOINT_EVERY=$checkpoint" --setenv="K1_GGUF=$gguf" \
    --setenv="K1_RUNTIME_BIN=$bin" --setenv="K1_RUNTIME_LIB=${K1_RUNTIME_LIB:-}" \
    bash "$here/finals_gate_run.sh"

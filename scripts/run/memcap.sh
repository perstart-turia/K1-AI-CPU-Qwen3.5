#!/usr/bin/env bash
# memcap.sh — 在受限 cgroup v2 中运行命令，并报告峰值内存（memory.peak / oom_kill）。
#
# 用法:
#   K1BENCH_MEMCAP=7G K1BENCH_PEAKFILE=/tmp/peak.env memcap.sh llama-bench ...
# 环境变量: K1BENCH_MEMCAP（默认 7G）、K1BENCH_PEAKFILE（峰值输出，可留空）
# 输出文件格式: peak_bytes / peak_mb / oom_kill / oom_group_kill / memcap
# 退出码: 97 非 cgroup v2；98 无法创建 cgroup；99 无法加入 cgroup；
#         其余为被测命令自身的退出码（被 OOM killer 杀掉时通常是 137）
# 说明: 故意不用 set -e —— 必须拿到被测命令的 rc 后继续写峰值文件。
set -uo pipefail

usage() {
    cat <<'EOF'
用法:
  K1BENCH_MEMCAP=7G K1BENCH_PEAKFILE=/tmp/peak.env memcap.sh <命令> [参数...]
环境变量:
  K1BENCH_MEMCAP    cgroup memory.max，默认 7G
  K1BENCH_PEAKFILE  峰值输出路径（peak_bytes/peak_mb/oom_kill/oom_group_kill/memcap）
退出码:
  97 非 cgroup v2；98 无法创建 cgroup；99 无法加入 cgroup；其余为被测命令 rc
EOF
}

case "${1:-}" in
    -h | --help) usage; exit 0 ;;
esac
if [ "$#" -eq 0 ]; then
    echo "memcap: 缺少要执行的命令（-h 查看帮助）" >&2
    exit 2
fi

CAP="${K1BENCH_MEMCAP:-7G}"
PEAKFILE="${K1BENCH_PEAKFILE:-}"
CG=/sys/fs/cgroup/k1bench

if [ "$(stat -fc %T /sys/fs/cgroup)" != "cgroup2fs" ]; then
    echo "memcap: 需要 cgroup v2" >&2
    exit 97
fi


if [ -d "$CG" ]; then
    if [ -f "$CG/cgroup.procs" ]; then
        while read -r p; do
            [ -n "$p" ] && echo "$p" > /sys/fs/cgroup/cgroup.procs 2>/dev/null
        done < "$CG/cgroup.procs"
    fi
    rmdir "$CG" 2>/dev/null
fi

mkdir -p "$CG" 2>/dev/null || { echo "memcap: 无法创建 $CG" >&2; exit 98; }
echo "$CAP" > "$CG/memory.max" 2>/dev/null
echo 0 > "$CG/memory.swap.max" 2>/dev/null
echo 0 > "$CG/memory.oom.group" 2>/dev/null || true

echo $$ > "$CG/cgroup.procs" 2>/dev/null || { echo "memcap: 无法加入 cgroup" >&2; exit 99; }

"$@"
RC=$?

PEAK=$(cat "$CG/memory.peak" 2>/dev/null || echo 0)
OOMK=$(awk '/^oom_kill /{print $2}' "$CG/memory.events" 2>/dev/null || echo 0)
OOMG=$(awk '/^oom_group_kill /{print $2}' "$CG/memory.events" 2>/dev/null || echo 0)

echo $$ > /sys/fs/cgroup/cgroup.procs 2>/dev/null
rmdir "$CG" 2>/dev/null

if [ -n "$PEAKFILE" ]; then
    {
        echo "peak_bytes=$PEAK"
        echo "peak_mb=$(( PEAK / 1048576 ))"
        echo "oom_kill=$OOMK"
        echo "oom_group_kill=$OOMG"
        echo "memcap=$CAP"
    } > "$PEAKFILE"
fi

printf 'memcap: peak=%.1f MiB oom_kill=%s rc=%s\n' \
    "$(awk -v p="$PEAK" 'BEGIN{print p/1048576}')" "$OOMK" "$RC" >&2
exit "$RC"

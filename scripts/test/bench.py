                      
"""bench.py — llama-bench 矩阵驱动，产出整洁 CSV/JSONL 结果。

设计目标（对应赛题"给出测试口径"的评分点）：
  * 一次调用扫完 model × threads × fa × ub 组合，减少手工误差；
  * 每条记录都带上完整环境与参数元数据，任何人可据此复现；
  * 强制在 cgroup 内存上限内运行，记录 memory.peak 与 oom_kill；
  * 记录 vendor / 自编译二进制各自的 build 标识，避免混淆来源。

用法示例（在提交包根目录执行）：
  python3 scripts/test/bench.py --models models/gguf/ours-2B-Q4_0.gguf \\
      --threads 4 --fa 0 --batch 2048 --ubatch 512 --ctk f16 --ctv f16 \\
      -p 512 -n 128 -r 3 --label base-ours-km --memcap 7G --out results/bench.csv

需要：llama-bench 在 PATH 中（可用 --bench-bin 指定绝对路径）；
cgroup 包装用 ../run/memcap.sh（缺失即报错退出；仅调试场景可显式加 --no-memcap）。
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
import time

FIELDS = [
    "ts", "label", "env_note", "bench_bin", "bench_build", "banner", "model", "quant", "model_mib",
    "params_m", "threads", "fa", "batch", "ubatch", "ctk", "ctv", "mmap",
    "depth", "test", "n_prompt", "n_gen", "n_rep", "t_s", "t_s_sd",
    "t_s_min", "t_s_max", "peak_mb", "oom_kill", "memcap", "rc",
]

ENV_KEYS = ["model", "kernel", "governor", "max_freq", "mem_total_kb", "swap_kb"]


def sh(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def collect_env() -> dict:
    env = {}
    try:
        env["model"] = open("/proc/device-tree/model", "rb").read().decode().strip("\x00").strip()
    except OSError:
        env["model"] = "unknown"
    env["kernel"] = os.uname().release
    try:
        env["governor"] = open(
            "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
        ).read().strip()
        env["max_freq"] = open(
            "/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq"
        ).read().strip()
    except OSError:
        env["governor"] = env["max_freq"] = "unknown"
    for line in open("/proc/meminfo"):
        if line.startswith("MemTotal"):
            env["mem_total_kb"] = line.split()[1]
        elif line.startswith("SwapTotal"):
            env["swap_kb"] = line.split()[1]
    return env


def pkg_version(binpath: str) -> str:
    """二进制不支持 --version 时（厂商 llama-bench 就是），用 dpkg 包版本做身份锚点。"""
    try:
        r = subprocess.run(
            ["dpkg-query", "-S", os.path.realpath(binpath)],
            capture_output=True, text=True, timeout=30,
        )
        pkg = (r.stdout.split(":")[0] or "").strip()
        if pkg:
            q = subprocess.run(
                ["dpkg-query", "-W", "-f=${Version}", pkg],
                capture_output=True, text=True, timeout=30,
            )
            if q.stdout.strip():
                return f"{pkg}={q.stdout.strip()}"
    except Exception:                
        pass
    return ""


def bench_identity(binpath: str) -> str:
    """二进制身份：优先 --version；失败则回落到 dpkg 包版本。"""
    try:
        r = sh([binpath, "--version"], timeout=60)
        for line in (r.stdout + r.stderr).splitlines():
            line = line.strip()
            if line.startswith("version:") or line.startswith("build:"):
                return line.replace(",", ";")
    except Exception:                
        pass
    return pkg_version(binpath) or "unknown"


def parse_banner(text: str) -> str:
    """从运行期输出里抽 SpacemiT 运行时横幅的关键字段（每轮都会打印）。

    这些字段是报告里"优化来源"的证据：use_ime1 表示 IME1 内核是否启用，
    mem_backend/cpu_mask 决定内存后端与线程落核，必须逐行留档。
    """
    keys = {
        "num_cores", "num_perfer_cores", "use_ime1", "use_ime2",
        "mem_backend", "cpu_mask", "exclude_main_thread",
    }
    for line in text.splitlines():
        if "CPU_RISCV64_SPACEMIT" not in line or "num_cores" not in line:
            continue
        parts = []
        for chunk in line.split(","):
            chunk = chunk.strip()
            name = chunk.split(":")[0].strip()
            if name in keys:
                parts.append(chunk.replace(" ", ""))
        return ";".join(parts)
    return ""


def drop_caches() -> None:
    """清页缓存，避免上一次运行的缓存影响 mmap 场景与内存读数。"""
    try:
        subprocess.run(["sync"], check=False, timeout=120)
        with open("/proc/sys/vm/drop_caches", "w") as f:
            f.write("3\n")
    except OSError:
        pass                            


def parse_bench_json(text: str) -> list[dict]:
    """llama-bench -o json 输出解析（兼容对象或数组、兼容前后有杂行）。"""
    text = text.strip()
    if not text:
        return []
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        start = min(
            [i for i in (text.find("["), text.find("{")) if i >= 0], default=-1
        )
        if start < 0:
            return []
        try:
            data = json.loads(text[start:])
        except json.JSONDecodeError:
            return []
    if isinstance(data, dict):
        data = [data]
    return [d for d in data if isinstance(d, dict)]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(
        epilog="cgroup 包装用 scripts/run/memcap.sh（先找本脚本同目录，再找 ../run/）；缺失即报错退出，"
               "只有显式 --no-memcap 才无上限运行（仅调试）。",
    )
    ap.add_argument("--models", nargs="+", required=True)
    ap.add_argument("--threads", default="4,8", help="逗号分隔，交给 llama-bench 多值扫描")
    ap.add_argument("--fa", default="0", help="逗号分隔的 0/1")
    ap.add_argument("--batch", default="2048")
    ap.add_argument("--ubatch", default="512")
    ap.add_argument("--ctk", default="f16")
    ap.add_argument("--ctv", default="f16")
    ap.add_argument("--mmap", default=None, help="0 或 1；None 表示用默认")
    ap.add_argument("-p", "--n-prompt", default="512")
    ap.add_argument("-n", "--n-gen", default="128")
    ap.add_argument("-d", "--depth", default=None)
    ap.add_argument("-r", "--reps", default="3")
    ap.add_argument("--label", default="run")
    ap.add_argument(
        "--env-note",
        default="",
        help="记录本次运行前设置的环境变量（如 SPACEMIT_MEM_BACKEND=thp），仅落 CSV 便于归因",
    )
    ap.add_argument("--bench-bin", default=None)
    ap.add_argument("--memcap", default="7G", help="cgroup 内存上限")
    ap.add_argument("--no-memcap", action="store_true", help="不加内存限制（仅调试用）")
    ap.add_argument("--out", default="results/bench.csv")
    ap.add_argument("--keep-raw-dir", default="results/raw")
    ap.add_argument("--extra", default="", help="附加给 llama-bench 的参数串")
    args = ap.parse_args(argv[1:])

    bench = args.bench_bin or shutil.which("llama-bench")
    if not bench:
        print("bench.py: 找不到 llama-bench", file=sys.stderr)
        return 2
    bench = os.path.abspath(bench)

                                                            
    here = os.path.dirname(os.path.abspath(__file__))
    memcap_sh = None
    for cand in (os.path.join(here, "memcap.sh"), os.path.join(here, "..", "run", "memcap.sh")):
        if os.path.exists(cand):
            memcap_sh = os.path.abspath(cand)
            break
    if not args.no_memcap and memcap_sh is None:
        print("bench.py: 找不到 memcap.sh（预期 scripts/run/memcap.sh）；", file=sys.stderr)
        print("          测量需要 cgroup 口径，确要无上限运行请显式加 --no-memcap", file=sys.stderr)
        return 2
    use_memcap = not args.no_memcap

    os.makedirs(os.path.dirname(args.out) or ".", exist_ok=True)
    os.makedirs(args.keep_raw_dir, exist_ok=True)
    env = collect_env()
    build = bench_identity(bench)
    print(f"[bench] binary   : {bench}")
    print(f"[bench] build    : {build}")
    print(f"[bench] env      : {env}")
    print(f"[bench] memcap   : {'off' if not use_memcap else args.memcap}")

    write_header = not os.path.exists(args.out)
    rows: list[dict] = []

    for model in args.models:
        stamp = time.strftime("%H%M%S")
        raw_json = os.path.join(args.keep_raw_dir, f"{stamp}_{args.label}_{os.path.basename(model)}.json")
        cmd = [
            bench, "-m", os.path.abspath(model),
            "-t", args.threads, "-fa", args.fa,
            "-b", args.batch, "-ub", args.ubatch,
            "-ctk", args.ctk, "-ctv", args.ctv,
            "-r", args.reps, "-o", "json",
        ]
        if args.mmap is not None:
            cmd += ["-mmp", args.mmap]
        cmd += ["-p", args.n_prompt, "-n", args.n_gen]
        if args.depth:
            cmd += ["-d", args.depth]
        if args.extra:
            cmd += args.extra.split()

        drop_caches()
        peak_env = os.path.join(args.keep_raw_dir, f"{stamp}_peak.env")
        run_cmd = cmd
        run_env = dict(os.environ)
        if use_memcap:
            run_env["K1BENCH_MEMCAP"] = args.memcap
            run_env["K1BENCH_PEAKFILE"] = peak_env
            run_cmd = ["bash", memcap_sh] + cmd

        print(f"[bench] run: {' '.join(cmd)}")
        t0 = time.time()
        proc = subprocess.run(run_cmd, capture_output=True, text=True, env=run_env)
        dt = time.time() - t0
        open(raw_json, "w").write(proc.stdout or "")

        peak = {}
        if os.path.exists(peak_env):
            for line in open(peak_env):
                k, _, v = line.strip().partition("=")
                peak[k] = v
        items = parse_bench_json(proc.stdout)
        if not items:
            print(
                f"[bench] 无结果 rc={proc.returncode} stderr={proc.stderr[-600:]}",
                file=sys.stderr,
            )
        for it in items:
            n_prompt = it.get("n_prompt") or 0
            n_gen = it.get("n_gen") or 0
            test = f"pp{n_prompt}" if n_gen == 0 else f"tg{n_gen}"
            samples = it.get("samples_ts") or []
            row = {
                "ts": time.strftime("%Y-%m-%dT%H:%M:%S"),
                "label": args.label,
                "env_note": args.env_note,
                "bench_bin": bench,
                "bench_build": build,
                "banner": parse_banner(proc.stderr or ""),
                "model": os.path.basename(model),
                "quant": it.get("model_type", ""),
                "model_mib": round((it.get("model_size") or 0) / 1048576, 1),
                "params_m": round((it.get("model_n_params") or 0) / 1e6, 2),
                "threads": it.get("n_threads"),
                "fa": args.fa,
                "batch": it.get("n_batch", args.batch),
                "ubatch": it.get("n_ubatch", args.ubatch),
                "ctk": args.ctk,
                "ctv": args.ctv,
                "mmap": args.mmap,
                "depth": it.get("n_depth", args.depth),
                "test": test,
                "n_prompt": n_prompt,
                "n_gen": n_gen,
                "n_rep": it.get("n_rep", args.reps),
                "t_s": round(it.get("avg_ts") or 0, 4),
                "t_s_sd": round(it.get("stddev_ts") or 0, 4),
                "t_s_min": round(min(samples), 4) if samples else "",
                "t_s_max": round(max(samples), 4) if samples else "",
                "peak_mb": peak.get("peak_mb", ""),
                "oom_kill": peak.get("oom_kill", ""),
                "memcap": peak.get("memcap", ""),
                "rc": proc.returncode,
            }
            rows.append(row)
        print(f"[bench] rc={proc.returncode} wall={dt:.1f}s rows={len(items)}")

    with open(args.out, "a", newline="") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS)
        if write_header:
            w.writeheader()
        for r in rows:
            w.writerow(r)

    envfile = os.path.join(os.path.dirname(args.out) or ".", "env_snapshot.json")
    json.dump({"env": env, "build": build, "binary": bench}, open(envfile, "w"), indent=2)
    print(f"[bench] 写入 {len(rows)} 行 -> {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

                      
"""phase1_run.py — 阶段一单次测量原语（llama-completion 控制变量实验）。

与 bench.py（llama-bench）不同，本脚本驱动 llama-completion，解析其
common_perf_print 输出，产出 prefill / decode / TTFT / 内存 的完整口径行。
每条 JSONL 记录都带完整参数与环境元数据，可复现、可归因。

设计原则（对应第一阶段实验计划）：
  * 每次只变一个参数，其余全部冻结；
  * 固定输入文件 + 固定 seed + 贪心采样 + --ignore-eos 固定生成长度；
  * 强制 cgroup 内存上限（memcap.sh），记录 memory.peak 与 oom_kill；
  * 记录 SpacemiT 运行时横幅（num_perfer_cores / use_ime1 / mem_backend 等）
    与 system_info 的实际线程（n_threads / n_threads_batch）。

用法示例（板上，在提交包根目录执行）：
  python3 scripts/run/phase1_run.py \
    --model models/gguf/ours-2B-Q4_0.gguf --input testset/phase1_M.txt \
    --label A_T0_2B --threads 4 --threads-batch 4 --batch 2048 --ubatch 512 \
    --fa off --ctk f16 --ctv f16 --ctx 8192 --n-gen 128 --ignore-eos \
    --seed 42 --reasoning off --repeat-penalty 1.0 \
    --memcap 7G --out results/phase1/runs.jsonl
依赖：同目录的 memcap.sh（强制 7G cgroup；--no-memcap 仅调试用）；--bin 默认 /usr/bin/llama-completion，
可用环境变量 LLAMA_COMPLETION_BIN 覆盖。
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import threading
import time


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def collect_env() -> dict:
    """环境快照：不设置任何 SPACEMIT 变量，只记录现状。"""
    env = {"spacemit_env": ""}
    try:
        r = sh(["bash", "-lc", "env | grep -E '^SPACEMIT' | sort"])
        env["spacemit_env"] = r.stdout.strip().replace("\n", ";")
    except Exception:
        pass
    try:
        env["loadavg"] = open("/proc/loadavg").read().strip()
    except OSError:
        env["loadavg"] = ""
    try:
        env["governor"] = open(
            "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"
        ).read().strip()
    except OSError:
        env["governor"] = ""
    try:
        env["cpu0_freq_khz"] = open(
            "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq"
        ).read().strip()
    except OSError:
        env["cpu0_freq_khz"] = ""
                                  
    env["temp_mc"] = ""
    try:
        zones = sorted(glob_zones())
        for z in zones:
            try:
                v = int(open(z).read().strip()) // 1000
                env["temp_mc"] = str(v)
                break
            except (OSError, ValueError):
                continue
    except Exception:
        pass
    return env


def glob_zones():
    import glob as _g
    return _g.glob("/sys/class/thermal/thermal_zone*/temp")


def parse_banner(text: str) -> str:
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


def build_identity(binpath: str) -> str:
    try:
        r = sh([binpath, "--version"], timeout=60)
        for line in (r.stdout + r.stderr).splitlines():
            line = line.strip()
            if line.startswith("version:"):
                return line.replace(",", ";")
    except Exception:
        pass
    return "unknown"


def parse_float(text: str, pattern: str) -> float | None:
    m = re.search(pattern, text)
    return float(m.group(1)) if m else None


def parse_int(text: str, pattern: str) -> int | None:
    m = re.search(pattern, text)
    return int(m.group(1)) if m else None


def main(argv) -> int:
    ap = argparse.ArgumentParser(
        epilog="依赖同目录 memcap.sh（7G cgroup 包装，缺失即报错退出；--no-memcap 仅调试）。"
               "--bin 默认 /usr/bin/llama-completion，可用环境变量 LLAMA_COMPLETION_BIN 覆盖。",
    )
    ap.add_argument("--model", required=True)
    ap.add_argument("--input", required=True, help="模板化提示词文件")
    ap.add_argument("--label", required=True)
    ap.add_argument("--exp", default="", help="实验编号 A/B/C/D")
    ap.add_argument("--bin", default=os.environ.get("LLAMA_COMPLETION_BIN", "/usr/bin/llama-completion"))
    ap.add_argument("--threads", default="4")
    ap.add_argument("--threads-batch", default=None, help="缺省=与 threads 相同")
    ap.add_argument("--batch", default="2048")
    ap.add_argument("--ubatch", default="512")
    ap.add_argument("--fa", default="off")
    ap.add_argument("--ctk", default="f16")
    ap.add_argument("--ctv", default="f16")
    ap.add_argument("--ctx", default="8192")
    ap.add_argument("--n-gen", default="128")
    ap.add_argument("--seed", default="42")
    ap.add_argument("--reasoning", default="off")
    ap.add_argument("--repeat-penalty", default="1.0")
    ap.add_argument("--ignore-eos", action="store_true")
    ap.add_argument("--model-sha256", default="", help="冻结的模型 sha256（引用值）")
    ap.add_argument("--memcap", default="7G")
    ap.add_argument("--no-memcap", action="store_true")
    ap.add_argument("--out", default="results/phase1/runs.jsonl")
    ap.add_argument("--raw-dir", default="results/phase1/raw")
    args = ap.parse_args(argv[1:])

    model_abs = os.path.abspath(args.model)
    input_abs = os.path.abspath(args.input)
    tb = args.threads_batch if args.threads_batch else args.threads

    if not os.path.exists(model_abs):
        print(f"[phase1] FATAL: model not found: {model_abs}", file=sys.stderr)
        return 2
    if not os.path.exists(input_abs):
        print(f"[phase1] FATAL: input not found: {input_abs}", file=sys.stderr)
        return 2

                                                        
                              
    memcap_sh = os.path.join(os.path.dirname(os.path.abspath(__file__)), "memcap.sh")
    if not os.path.exists(memcap_sh):
        print(f"[phase1] FATAL: memcap.sh not found next to this script: {memcap_sh}", file=sys.stderr)
        return 2
    use_memcap = not args.no_memcap

    if not os.path.exists(args.bin):
        print(f"[phase1] FATAL: llama-completion not found: {args.bin}"
              f"（用 --bin 或环境变量 LLAMA_COMPLETION_BIN 指定）", file=sys.stderr)
        return 2

    os.makedirs(os.path.dirname(args.out) or ".", exist_ok=True)
    os.makedirs(args.raw_dir, exist_ok=True)

    cmd = [
        args.bin, "-m", model_abs,
        "-t", args.threads, "-tb", tb,
        "-b", args.batch, "-ub", args.ubatch,
        "-fa", args.fa,
        "-ctk", args.ctk, "-ctv", args.ctv,
        "-c", args.ctx, "-n", args.n_gen,
        "--temp", "0", "--top-k", "1",
        "--repeat-penalty", args.repeat_penalty,
        "-s", args.seed,
        "--reasoning", args.reasoning,
        "-cnv", "-st", "--no-display-prompt",
        "-f", input_abs,
    ]
    if args.ignore_eos:
        cmd.append("--ignore-eos")

    stamp = time.strftime("%H%M%S")
    raw_log = os.path.join(args.raw_dir, f"{stamp}_{args.label}.log")
    peak_env = os.path.join(args.raw_dir, f"{stamp}_{args.label}_peak.env")

    run_cmd = cmd
    run_env = dict(os.environ)
    if use_memcap:
        run_env["K1BENCH_MEMCAP"] = args.memcap
        run_env["K1BENCH_PEAKFILE"] = peak_env
        run_cmd = ["bash", memcap_sh] + cmd

    t0 = time.time()
    proc = subprocess.Popen(run_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=run_env)

                                                           
    peak_rss_kb = [0]

    def _sample_rss():
        llama_pid = None
        while proc.poll() is None:
            try:
                if llama_pid is None:
                    out = subprocess.run(
                        ["pgrep", "-f", "llama-completion"], capture_output=True, text=True, timeout=5
                    ).stdout
                    for p in out.split():
                        if p.isdigit() and int(p) != proc.pid:
                            try:
                                if "llama" in open("/proc/%s/comm" % p).read().strip():
                                    llama_pid = int(p)
                                    break
                            except OSError:
                                pass
                if llama_pid:
                    with open("/proc/%d/status" % llama_pid) as f:
                        for line in f:
                            if line.startswith("VmRSS:"):
                                rss = int(line.split()[1])
                                if rss > peak_rss_kb[0]:
                                    peak_rss_kb[0] = rss
                                break
            except OSError:
                pass
            time.sleep(0.5)

    sampler = threading.Thread(target=_sample_rss, daemon=True)
    sampler.start()
    out_text, err_text = proc.communicate()
    sampler.join(timeout=3)
    wall_s = time.time() - t0

    merged = (out_text or "") + "\n" + (err_text or "")
    open(raw_log, "w").write(merged)

    peak = {}
    if os.path.exists(peak_env):
        for line in open(peak_env):
            k, _, v = line.strip().partition("=")
            peak[k] = v

            
    n_threads = parse_int(merged, r"n_threads = (\d+)")
    n_threads_batch = parse_int(merged, r"n_threads_batch = (\d+)")
    n_ctx = parse_int(merged, r"n_ctx = (\d+)")
    n_batch = parse_int(merged, r"n_batch = (\d+)")
    n_predict = parse_int(merged, r"n_predict = (\d+)")

    load_ms = parse_float(merged, r"load time =\s+([\d.]+) ms")
    prompt_ms = parse_float(merged, r"prompt eval time =\s+([\d.]+) ms")
    prompt_tok = parse_int(merged, r"prompt eval time =\s+[\d.]+ ms /\s+(\d+) tokens")
    eval_ms = parse_float(merged, r"eval time =\s+([\d.]+) ms /\s+\d+ runs")
    eval_runs = parse_int(merged, r"eval time =\s+[\d.]+ ms /\s+(\d+) runs")
    total_ms = parse_float(merged, r"total time =\s+([\d.]+) ms")

    prefill_tps = (prompt_tok / (prompt_ms / 1000.0)) if (prompt_ms and prompt_tok) else None
    decode_tps = (eval_runs / (eval_ms / 1000.0)) if (eval_ms and eval_runs) else None
                                                           
    ttft_ms = None
    if prompt_ms is not None and eval_ms is not None and eval_runs:
        ttft_ms = prompt_ms + (eval_ms / eval_runs)

    env = collect_env()
    rec = {
        "ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "label": args.label,
        "exp": args.exp,
        "model": os.path.basename(args.model),
        "model_sha256": args.model_sha256,
        "model_size": os.path.getsize(model_abs),
        "bin": args.bin,
        "build": build_identity(args.bin),
        "banner": parse_banner(merged),
        "t": args.threads,
        "tb": tb,
        "n_threads": n_threads,
        "n_threads_batch": n_threads_batch,
        "b": args.batch,
        "ub": args.ubatch,
        "n_batch": n_batch,
        "fa": args.fa,
        "ctk": args.ctk,
        "ctv": args.ctv,
        "ctx": n_ctx if n_ctx is not None else args.ctx,
        "n_gen": args.n_gen,
        "n_predict": n_predict,
        "seed": args.seed,
        "reasoning": args.reasoning,
        "repeat_penalty": args.repeat_penalty,
        "ignore_eos": args.ignore_eos,
        "input": os.path.basename(args.input),
        "prompt_tok": prompt_tok,
        "load_ms": round(load_ms, 2) if load_ms else None,
        "prefill_ms": round(prompt_ms, 2) if prompt_ms else None,
        "prefill_tps": round(prefill_tps, 4) if prefill_tps else None,
        "decode_ms": round(eval_ms, 2) if eval_ms else None,
        "decode_runs": eval_runs,
        "decode_tps": round(decode_tps, 4) if decode_tps else None,
        "ttft_ms": round(ttft_ms, 2) if ttft_ms else None,
        "total_ms": round(total_ms, 2) if total_ms else None,
        "wall_s": round(wall_s, 1),
        "peak_mb": peak.get("peak_mb", ""),
        "peak_rss_mb": round(peak_rss_kb[0] / 1024.0, 1),
        "oom_kill": peak.get("oom_kill", ""),
        "memcap": peak.get("memcap", ""),
        "rc": proc.returncode,
        "spacemit_env": env["spacemit_env"],
        "loadavg": env["loadavg"],
        "governor": env["governor"],
        "cpu0_freq_khz": env["cpu0_freq_khz"],
        "temp_mc": env["temp_mc"],
    }

    with open(args.out, "a") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")

                                        
    def _f(v, nd=0):
        return "NA" if v is None else f"{v:.{nd}f}"

    print(
        f"[phase1] {args.label} rc={proc.returncode} "
        f"prompt={_f(prompt_tok)}t/{_f(prompt_ms)}ms/{_f(prefill_tps,3)}tps "
        f"decode={_f(eval_runs)}r/{_f(eval_ms)}ms/{_f(decode_tps,3)}tps "
        f"ttft~{_f(ttft_ms)}ms peak={peak.get('peak_mb','')}MiB",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    import sys
    sys.exit(main(sys.argv))

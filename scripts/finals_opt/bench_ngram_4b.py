#!/usr/bin/env python3
"""Benchmark draftless N-gram speculative decoding on K1 4B/2B Q4_0.

Measures decode throughput (tokens/s), draft acceptance rate, TTFT, and
byte-exact output equivalence across 3 representative edge tasks:
  1. code_edit   : refactor existing Python code (high prompt overlap)
  2. doc_extract : extract structured fields from a technical manual (RAG/QA)
  3. open_qa     : open-ended RISC-V explanation (regression check for low-overlap)
"""
from __future__ import annotations

import json
import sys
import time
from pathlib import Path
from urllib.request import Request, urlopen

BASE = "http://127.0.0.1:18080"

CODE_SNIPPET = """def process_sensor_readings(records):
    total_voltage = 0.0
    total_current = 0.0
    valid_count = 0
    for item in records:
        if item["status"] == "OK":
            total_voltage += item["voltage"]
            total_current += item["current"]
            valid_count += 1
    avg_voltage = total_voltage / valid_count
    avg_current = total_current / valid_count
    return {
        "avg_voltage": avg_voltage,
        "avg_current": avg_current,
        "valid_count": valid_count,
    }
"""

MANUAL_EXCERPT = """K1 Edge Controller Maintenance Procedure (Rev 4.2):
1. Inspection Step A (Intake Filter): Check the intake filter mesh under normal lighting. If dust accumulation exceeds 2 mm, remove the filter cartridge and clean it using a dry anti-static brush. Record ticket code FILTER-208.
2. Inspection Step B (Cooling Fan): Measure fan RPM at 12V nominal supply. Acceptable range is 2400 to 3200 RPM. If abnormal vibration is detected, replace fan module FAN-415 and log vibration alert.
3. Inspection Step C (Power Rail): Verify the 5.0V rail stays between 4.85V and 5.15V under full load. If voltage drops below 4.85V, inspect regulator U12 and record ticket code PWR-903.
4. Inspection Step D (Thermal Sensor): Confirm SoC temperature remains below 75 C during sustained operation. If temperature exceeds 80 C, throttle workload and file ticket code THM-112.
"""


def build_tasks() -> list[dict]:
    def wrap(sys_msg: str, user_msg: str) -> str:
        return (
            f"<|im_start|>system\n{sys_msg}<|im_end|>\n"
            f"<|im_start|>user\n{user_msg}<|im_end|>\n"
            "<|im_start|>assistant\n<think>\n\n</think>\n\n"
        )

    return [
        {
            "id": "code_edit",
            "category": "code_refactoring",
            "n_predict": 128,
            "prompt": wrap(
                "You are a concise Python engineer. Output only the updated Python function.",
                "Update the Python function below so that if valid_count == 0 it returns "
                '{"avg_voltage": 0.0, "avg_current": 0.0, "valid_count": 0}, and also track '
                '"max_voltage". Keep all existing variable names and dictionary keys identical:\n\n'
                + CODE_SNIPPET,
            ),
        },
        {
            "id": "doc_extract",
            "category": "manual_extraction",
            "n_predict": 128,
            "prompt": wrap(
                "You are a precise technical assistant. Copy exact field names and ticket codes from the manual.",
                "Based on the maintenance procedure below, list each inspection step (Step A to Step D) "
                "with its exact component name, threshold condition, and exact ticket code:\n\n"
                + MANUAL_EXCERPT,
            ),
        },
        {
            "id": "open_qa",
            "category": "open_generation",
            "n_predict": 128,
            "prompt": wrap(
                "You are a helpful computer architecture tutor.",
                "Explain in 4 concise bullet points why local LLM decoding on an 8GB RISC-V CPU "
                "is usually limited by memory bandwidth rather than compute throughput.",
            ),
        },
    ]


def run_completion(prompt: str, n_predict: int) -> dict:
    payload = {
        "prompt": prompt,
        "id_slot": 0,
        "cache_prompt": False,
        "stream": True,
        "n_predict": n_predict,
        "temperature": 0,
        "top_k": 1,
        "seed": 42,
    }
    req = Request(
        BASE + "/completion",
        json.dumps(payload).encode("utf-8"),
        {"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    first_s = None
    chunks: list[str] = []
    meta = None
    with urlopen(req, timeout=600) as resp:
        for raw in resp:
            if not raw.startswith(b"data:"):
                continue
            data = raw[5:].strip()
            if data == b"[DONE]":
                break
            ev = json.loads(data)
            txt = ev.get("content", "")
            if ev.get("stop"):
                meta = ev
            if txt:
                if first_s is None:
                    first_s = time.perf_counter() - t0
                chunks.append(txt)
    total_s = time.perf_counter() - t0
    if meta is None:
        raise RuntimeError("Missing final SSE event")
    timings = meta.get("timings") or {}
    pred_n = timings.get("predicted_n", 0)
    decode_wall_s = (total_s - first_s) if first_s is not None else total_s
    wall_decode_tps = ((pred_n - 1) / decode_wall_s) if (pred_n > 1 and decode_wall_s > 0) else 0.0
    draft_n = timings.get("draft_n", 0)
    draft_acc = timings.get("draft_n_accepted", 0)
    return {
        "ttft_s": round(first_s, 4) if first_s is not None else None,
        "total_s": round(total_s, 4),
        "wall_decode_tps": round(wall_decode_tps, 4),
        "prompt_n": timings.get("prompt_n"),
        "prompt_per_second": timings.get("prompt_per_second"),
        "predicted_n": pred_n,
        "predicted_ms": timings.get("predicted_ms"),
        "predicted_per_second": timings.get("predicted_per_second"),
        "draft_n": draft_n,
        "draft_n_accepted": draft_acc,
        "draft_accept_rate": round(draft_acc / draft_n, 4) if draft_n else None,
        "stop_type": meta.get("stop_type"),
        "text": "".join(chunks),
    }


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: bench_ngram_4b.py <arm_name> <out_jsonl>", file=sys.stderr)
        return 2
    arm = sys.argv[1]
    out_path = Path(sys.argv[2])
    tasks = build_tasks()
    with out_path.open("a", encoding="utf-8") as fh:
        for task in tasks:
            res = run_completion(task["prompt"], task["n_predict"])
            rec = {"arm": arm, "task_id": task["id"], "category": task["category"], **res}
            line = json.dumps(rec, ensure_ascii=False)
            fh.write(line + "\n")
            fh.flush()
            print(
                f"[{arm}] {task['id']}: decode={res['predicted_per_second']:.3f} t/s "
                f"(wall={res['wall_decode_tps']:.3f}), draft={res['draft_n_accepted']}/{res['draft_n']} "
                f"({res['draft_accept_rate']}), ttft={res['ttft_s']}s, n={res['predicted_n']}",
                flush=True,
            )
    return 0


if __name__ == "__main__":
    sys.exit(main())

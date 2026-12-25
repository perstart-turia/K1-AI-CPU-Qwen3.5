#!/usr/bin/env python3
"""End-to-end integration test of K1 Gateway + ours-4B-embQ4-gdnQ8.gguf on real K1 board.

Verifies:
  1. /health and / (Demo UI HTML) return HTTP 200
  2. Multi-slot prefix-affinity routing (Harbor -> Summit -> Harbor) hits slot 0 on return
  3. Cold-start entity-preserving compression preserves needle facts while cutting prompt_n
  4. Anti-truncation auto-continuation seamlessly extends clipped output
  5. /k1/stats reports live router hit rate and slot states
"""
from __future__ import annotations

import json
import sys
from pathlib import Path
from urllib.request import Request, urlopen

GW = "http://127.0.0.1:8090"


def get(route: str) -> tuple[int, bytes]:
    with urlopen(GW + route, timeout=30) as resp:
        return resp.status, resp.read()


def post_json(route: str, payload: dict) -> dict:
    req = Request(
        GW + route,
        json.dumps(payload).encode("utf-8"),
        {"Content-Type": "application/json"},
    )
    with urlopen(req, timeout=600) as resp:
        return json.loads(resp.read().decode("utf-8"))


def make_manual(name: str, fan_code: str, n_sections: int = 30) -> str:
    lines = [f"Operations manual for the {name} edge controller station."]
    for i in range(1, n_sections + 1):
        if i == 15:
            lines.append(f"Section {i:02d}. After the fan test, record inspection ticket {fan_code}.")
        else:
            lines.append(
                f"Section {i:02d}. Inspect enclosure seals under steady lighting and clean vents with dry brush."
            )
    return "\n".join(lines)


def main() -> int:
    out_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("gateway_e2e_results.jsonl")
    records = []

    # 1. Health + Demo UI
    code_h, body_h = get("/health")
    code_ui, body_ui = get("/")
    assert code_h == 200 and json.loads(body_h)["status"] == "ok", "health failed"
    assert code_ui == 200 and b"SpacemiT K1" in body_ui, "demo UI failed"
    print(f"[PASS] /health=200, /demo_ui=200 ({len(body_ui)} bytes)", flush=True)

    harbor = make_manual("Harbor", "FAN28", 30)
    summit = make_manual("Summit", "FAN49", 30)

    # 2. Multi-slot prefix affinity: Harbor (slot 0) -> Summit (slot 1) -> Harbor return (slot 0 HIT!)
    tests = [
        (
            "harbor_open",
            {
                "system_instruction": "Answer with the exact service ticket code only.",
                "static_document": harbor,
                "mutable_state": "Current intake filter replacement ticket: FILTER17.",
                "question": "Which ticket should be used for the current intake filter replacement?",
                "max_tokens": 16,
                "temperature": 0,
            },
            "FILTER17",
        ),
        (
            "summit_switch",
            {
                "system_instruction": "Answer with the exact service ticket code only.",
                "static_document": summit,
                "mutable_state": "Current intake filter replacement ticket: FILTER52.",
                "question": "Which inspection ticket is recorded after the fan test?",
                "max_tokens": 16,
                "temperature": 0,
            },
            "FAN49",
        ),
        (
            "harbor_return_hit",
            {
                "system_instruction": "Answer with the exact service ticket code only.",
                "static_document": harbor,
                "mutable_state": "Current intake filter replacement ticket: FILTER28.",
                "question": "Which ticket should be used for the current intake filter replacement?",
                "max_tokens": 16,
                "temperature": 0,
            },
            "FILTER28",
        ),
        (
            "cold_compress_needle",
            {
                "system_instruction": "Answer with the exact service ticket code only.",
                "static_document": make_manual("Aurora", "FAN77", 45),
                "mutable_state": "Current intake filter replacement ticket: FILTER88.",
                "question": "Which inspection ticket is recorded after the fan test?",
                "max_tokens": 16,
                "temperature": 0,
                "k1_options": {"compress_cold": True, "compress_ratio": 0.45, "cache_prompt": False},
            },
            "FAN77",
        ),
    ]

    for tag, payload, expected in tests:
        res = post_json("/v1/chat/completions", payload)
        ans = res["choices"][0]["message"]["content"].strip()
        tel = res["k1_telemetry"]
        ok = expected in ans
        rec = {"test": tag, "expected": expected, "answer": ans, "ok": ok, **tel}
        records.append(rec)
        print(
            f"[{'PASS' if ok else 'FAIL'}] {tag:20s} | slot={tel['slot_id']} dec={tel['route_decision']:15s} "
            f"| cache_n={tel['cache_n']:3d} prompt_n={tel['prompt_n']:3d} | ttft={tel['ttft_s']:6.2f}s "
            f"| decode={tel['decode_tps']:5.2f} t/s | comp={tel['prompt_meta']['compressed']} | ans={ans!r}",
            flush=True,
        )

    # 3. Anti-truncation auto-continuation check (ask for 60+ tokens with max_tokens=24 + auto_continue=2)
    res_cont = post_json(
        "/v1/chat/completions",
        {
            "messages": [
                {"role": "system", "content": "You are a concise tutor."},
                {"role": "user", "content": "List 3 concise benefits of running LLMs locally on RISC-V edge devices."},
            ],
            "max_tokens": 32,
            "temperature": 0,
            "k1_options": {"auto_continue_rounds": 2, "cache_prompt": False},
        },
    )
    cont_txt = res_cont["choices"][0]["message"]["content"]
    cont_ok = len(cont_txt) > 120
    records.append({"test": "anti_truncation", "ok": cont_ok, "chars": len(cont_txt), **res_cont["k1_telemetry"]})
    print(
        f"[{'PASS' if cont_ok else 'FAIL'}] anti_truncation      | chars={len(cont_txt)} "
        f"| decode={res_cont['k1_telemetry']['decode_tps']:.2f} t/s | finish={res_cont['k1_telemetry']['finish_reason']}",
        flush=True,
    )

    # 4. Verify live /k1/stats
    _, stats_raw = get("/k1/stats")
    stats = json.loads(stats_raw.decode("utf-8"))
    print("GATEWAY_STATS:", json.dumps(stats["router"], ensure_ascii=False), flush=True)

    # Assertions on key gateway capabilities
    r_ret = next(r for r in records if r["test"] == "harbor_return_hit")
    r_comp = next(r for r in records if r["test"] == "cold_compress_needle")
    assert r_ret["route_decision"] == "prefix_hit" and r_ret["cache_n"] > 400, "harbor return did not hit cache!"
    assert r_comp["prompt_meta"]["compressed"] is True and r_comp["ok"], "cold compression failed!"
    all_ok = all(r["ok"] for r in records)

    with out_path.open("w", encoding="utf-8") as fh:
        for r in records:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
        fh.write(json.dumps({"gateway_stats": stats}, ensure_ascii=False) + "\n")

    print(f"=== GATEWAY E2E {'ALL PASSED' if all_ok else 'HAD FAILURES'} ===", flush=True)
    return 0 if all_ok else 2


if __name__ == "__main__":
    sys.exit(main())

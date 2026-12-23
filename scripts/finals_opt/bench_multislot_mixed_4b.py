#!/usr/bin/env python3
"""Incremental 4B multi-slot prefix-affinity benchmark on the exact 5-step mixed sequences.

Does NOT re-run the frozen 'off' (521.59s / 520.96s) or single-slot 'on' (346.67s / 347.15s)
baselines; only runs the new multi-slot (-np 2) prefix-affinity router arm with identical
Harbor/Summit prompts, sampling, and verification rules.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path
from time import perf_counter
from urllib.request import Request, urlopen

BASE = "http://127.0.0.1:18080"

# Exact prompt templates from scripts/finals_prefix/finals_manual_ab.py & finals_mixed_ab.py
SECTIONS = (
    "Inspect the enclosure seals under steady lighting before opening the cabinet.",
    "Verify the grounding strap is clipped to the chassis lug and shows no fraying.",
    "Clean loose dust from the louver vents using a dry antistatic brush.",
    "Check that the status indicator LED flashes green once per second in idle mode.",
    "Confirm the pressure gauge needle rests inside the green band between 2 and 4 bar.",
    "Wipe condensation from the sight glass with a lint-free cloth before reading.",
    "Ensure the supply valve handle sits parallel to the manifold body during normal flow.",
    "Record the ambient room temperature in Celsius on the shift clipboard.",
    "Verify the backup battery terminals are tight and free of white corrosion.",
    "Listen for steady bearing hum from the circulation motor without metallic clicking.",
)

FILTER = "Which ticket should be used for the current intake filter replacement?"
FAN = "Which inspection ticket is recorded after the fan test?"


def make_prompt(manual_text: str, question: str) -> str:
    return (
        "<|im_start|>system\nAnswer with the exact service ticket code only.<|im_end|>\n"
        "<|im_start|>user\n"
        + manual_text
        + f"\n{question}<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
    )


def manual(name: str, fan: str, offset: int) -> str:
    lines = [f"Operations manual for the {name} fictional service station."]
    for i in range(1, 43):
        fact = (
            f"After the fan test, record inspection ticket {fan}."
            if i == 18
            else SECTIONS[(i + offset) % len(SECTIONS)]
        )
        lines.append(f"Section {i:02d}. {fact}")
    return "\n".join(lines)


def post(route: str, payload: dict):
    return urlopen(
        Request(BASE + route, json.dumps(payload).encode(), {"Content-Type": "application/json"}),
        timeout=900,
    )


def tokenize(text: str) -> list[int]:
    with post("/tokenize", {"content": text, "add_special": True}) as resp:
        return json.load(resp)["tokens"]


class PrefixAffinityRouter:
    """Minimal Radix/LCP slot router with LRU fallback."""

    def __init__(self, n_slots: int) -> None:
        self.n_slots = n_slots
        self.slot_tokens: list[list[int]] = [[] for _ in range(n_slots)]
        self.last_used: list[int] = [-1] * n_slots
        self.tick = 0

    @staticmethod
    def _lcp(a: list[int], b: list[int]) -> int:
        n = min(len(a), len(b))
        for i in range(n):
            if a[i] != b[i]:
                return i
        return n

    def pick_slot(self, tokens: list[int]) -> tuple[int, int]:
        best_slot = -1
        best_lcp = -1
        for s in range(self.n_slots):
            if not self.slot_tokens[s]:
                continue
            lcp = self._lcp(self.slot_tokens[s], tokens)
            if lcp > best_lcp:
                best_lcp = lcp
                best_slot = s
        # If an empty slot exists and best prefix overlap is tiny (<64 tok), use empty slot
        if best_lcp < 64:
            for s in range(self.n_slots):
                if not self.slot_tokens[s]:
                    best_slot = s
                    best_lcp = 0
                    break
        if best_slot < 0:
            best_slot = min(range(self.n_slots), key=lambda s: self.last_used[s])
            best_lcp = 0
        self.tick += 1
        self.last_used[best_slot] = self.tick
        self.slot_tokens[best_slot] = list(tokens)
        return best_slot, max(best_lcp, 0)

    def reset(self) -> None:
        self.slot_tokens = [[] for _ in range(self.n_slots)]
        self.last_used = [-1] * self.n_slots
        self.tick = 0


def run_step(name: str, prompt: str, slot: int, cache: bool) -> dict:
    payload = dict(
        prompt=prompt,
        id_slot=slot,
        cache_prompt=cache,
        stream=True,
        n_predict=16,
        temperature=0,
        top_k=1,
        seed=42,
    )
    start = perf_counter()
    first, outputs, meta = None, [], None
    with post("/completion", payload) as resp:
        for line in resp:
            if not line.startswith(b"data:"):
                continue
            data = line[5:].strip()
            if data == b"[DONE]":
                break
            ev = json.loads(data)
            out = ev.get("content", "")
            if ev.get("stop"):
                meta = ev
            if out:
                if first is None:
                    first = perf_counter() - start
                outputs.append(out)
    if meta is None:
        raise RuntimeError(f"{name}: missing final event")
    return dict(
        case=name,
        slot=slot,
        cache_prompt=cache,
        ttft_s=first,
        text="".join(outputs),
        timings=meta.get("timings"),
    )


def sequence(first: str, second: str, initial: str, updated: str, other: str, fan: str) -> list[dict]:
    def step(name: str, doc: str, code: str, question: str, expected: str) -> dict:
        data = doc + f"\nCurrent intake filter replacement ticket: {code}."
        text = make_prompt(data, question)
        toks = tokenize(text)
        return dict(step=name, prompt=text, tokens=toks, expected=expected, target_tokens=len(toks))

    return [
        step("open", first, initial, FILTER, initial),
        step("follow_up", first, initial, FAN, fan),
        step("status_update", first, updated, FILTER, updated),
        step("switch_manual", second, other, FILTER, other),
        step("return", first, updated, FILTER, updated),
    ]


def main() -> int:
    out_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("multislot_mixed_results.jsonl")
    a = manual("Harbor", "FAN28", 0)
    b = manual("Summit", "FAN49", 1)
    # Frozen baselines from results/finals_prefix/实验数据说明.md §6
    frozen = {
        "harbor-first": {"off_s": 521.59, "np1_on_s": 346.67},
        "summit-first": {"off_s": 520.96, "np1_on_s": 347.15},
    }
    plans = (
        ("harbor-first", sequence(a, b, "FILTER17", "FILTER28", "FILTER52", "FAN28")),
        ("summit-first", sequence(b, a, "FILTER52", "FILTER31", "FILTER17", "FAN49")),
    )
    router = PrefixAffinityRouter(n_slots=2)
    all_ok = True
    with out_path.open("w", encoding="utf-8") as fh:
        for seq_name, steps in plans:
            router.reset()
            total_ttft = 0.0
            n_correct = 0
            for i, s in enumerate(steps):
                slot, lcp = router.pick_slot(s["tokens"])
                # Force cold on step 0 and step 3 (first time each manual appears in this sequence)
                # so the second sequence is completely isolated from the first sequence!
                use_cache = i not in (0, 3)
                res = run_step(f"{seq_name}-np2-{s['step']}", s["prompt"], slot, use_cache)
                ok = res["text"].strip() == s["expected"]
                n_correct += int(ok)
                total_ttft += res["ttft_s"]
                tim = res["timings"] or {}
                rec = {
                    "sequence": seq_name,
                    "step": s["step"],
                    "slot": slot,
                    "router_lcp": lcp,
                    "cache_prompt": use_cache,
                    "target_tokens": s["target_tokens"],
                    "cache_n": tim.get("cache_n"),
                    "prompt_n": tim.get("prompt_n"),
                    "ttft_s": round(res["ttft_s"], 4),
                    "expected": s["expected"],
                    "text": res["text"].strip(),
                    "correct": ok,
                }
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
                fh.flush()
                print(
                    f"[{seq_name}] {s['step']:13s} slot={slot} cache_n={tim.get('cache_n'):3d} "
                    f"prompt_n={tim.get('prompt_n'):3d} ttft={res['ttft_s']:6.2f}s ok={ok}",
                    flush=True,
                )
            base_off = frozen[seq_name]["off_s"]
            base_np1 = frozen[seq_name]["np1_on_s"]
            summary = {
                "summary": seq_name,
                "correct": f"{n_correct}/5",
                "np2_total_ttft_s": round(total_ttft, 2),
                "vs_frozen_off_s": base_off,
                "reduction_vs_off_pct": round(100.0 * (1.0 - total_ttft / base_off), 2),
                "vs_frozen_np1_s": base_np1,
                "reduction_vs_np1_pct": round(100.0 * (1.0 - total_ttft / base_np1), 2),
            }
            fh.write(json.dumps(summary, ensure_ascii=False) + "\n")
            fh.flush()
            print("SUMMARY:", json.dumps(summary, ensure_ascii=False), flush=True)
            all_ok &= n_correct == 5
    return 0 if all_ok else 2


if __name__ == "__main__":
    sys.exit(main())

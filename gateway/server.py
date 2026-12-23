"""K1 Edge Inference Scheduling Gateway (OpenAI-compatible + Live Telemetry + Demo UI).

Zero external dependencies (Python 3 standard library only) so it runs directly on
SpacemiT K1 Bianbu Linux and Windows development machines.

Features:
  - Radix/LCP multi-slot prefix-affinity routing (eliminates cross-document eviction thrashing)
  - Canonical prompt layout reordering (System -> Static Doc -> Mutable State -> Question)
  - Optional cold-start lightweight prompt compression for long unseen documents
  - Rolling history compaction for long multi-turn conversations (>8k inflection)
  - Automatic anti-truncation continuation when finish_reason == "length"
  - Real-time telemetry endpoint (/k1/stats) & built-in comparison UI (/)
"""
from __future__ import annotations

import argparse
import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.error import URLError
from urllib.request import Request, urlopen

from .prompt_optimizer import (
    canonicalize_structured_prompt,
    compact_multi_turn_messages,
    compress_cold_document,
    render_qwen35_chat,
)
from .radix_router import RadixSlotRouter


def _read_cgroup_memory_mb() -> float | None:
    """Read current/peak cgroup v2 memory usage on Linux if available."""
    for candidate in ("/sys/fs/cgroup/memory.current", "/proc/self/status"):
        p = Path(candidate)
        if not p.exists():
            continue
        try:
            text = p.read_text(encoding="utf-8", errors="ignore")
            if candidate.endswith("memory.current"):
                return round(int(text.strip()) / (1024 * 1024), 1)
            for ln in text.splitlines():
                if ln.startswith("VmRSS:"):
                    return round(int(ln.split()[1]) / 1024.0, 1)
        except (OSError, ValueError):
            continue
    return None


class K1GatewayEngine:
    """Core orchestration engine bridging client API calls and resident llama-server."""

    def __init__(
        self,
        backend_url: str = "http://127.0.0.1:18080",
        n_slots: int = 2,
        min_match_tokens: int = 64,
        enable_cold_compression: bool = False,
        cold_compress_ratio: float = 0.55,
        auto_continue_max_rounds: int = 0,
    ) -> None:
        self.backend_url = backend_url.rstrip("/")
        self.router = RadixSlotRouter(n_slots=n_slots, min_match_tokens=min_match_tokens)
        self.enable_cold_compression = enable_cold_compression
        self.cold_compress_ratio = cold_compress_ratio
        self.auto_continue_max_rounds = auto_continue_max_rounds
        self._stats_lock = threading.Lock()
        self._recent_requests: list[dict[str, Any]] = []

    def _backend_post(self, route: str, payload: dict, timeout: int = 900):
        req = Request(
            self.backend_url + route,
            json.dumps(payload).encode("utf-8"),
            {"Content-Type": "application/json"},
        )
        return urlopen(req, timeout=timeout)

    def tokenize(self, text: str) -> list[int]:
        with self._backend_post("/tokenize", {"content": text, "add_special": True}, timeout=60) as resp:
            return json.load(resp)["tokens"]

    def build_prompt_from_request(self, body: dict) -> tuple[str, dict]:
        """Accept either OpenAI `messages` or K1 structured fields (`static_document`, `mutable_state`, `question`)."""
        k1_opts = body.get("k1_options") or {}
        enable_thinking = bool(k1_opts.get("enable_thinking", False))
        compress_cold = bool(k1_opts.get("compress_cold", self.enable_cold_compression))
        compress_ratio = float(k1_opts.get("compress_ratio", self.cold_compress_ratio))

        meta = {"reordered": False, "compressed": False, "compacted_turns": False}

        if "static_document" in body:
            doc = str(body.get("static_document", ""))
            state = str(body.get("mutable_state", ""))
            question = str(body.get("question", ""))
            sys_msg = str(body.get("system_instruction", "You are a helpful, concise assistant."))
            if compress_cold:
                doc_new, did_comp = compress_cold_document(doc, question=question, target_ratio=compress_ratio)
                doc = doc_new
                meta["compressed"] = did_comp
            prompt = canonicalize_structured_prompt(sys_msg, doc, state, question, enable_thinking=enable_thinking)
            meta["reordered"] = True
            return prompt, meta

        messages = list(body.get("messages") or [])
        if not messages:
            raise ValueError("Request must include `messages` or `static_document`")

        compacted = compact_multi_turn_messages(messages)
        meta["compacted_turns"] = len(compacted) != len(messages)
        prompt = render_qwen35_chat(compacted, enable_thinking=enable_thinking)
        return prompt, meta

    def complete(self, body: dict) -> dict:
        prompt, prompt_meta = self.build_prompt_from_request(body)
        tokens = self.tokenize(prompt)
        route_info = self.router.route(tokens)

        k1_opts = body.get("k1_options") or {}
        use_cache = bool(k1_opts.get("cache_prompt", True))
        max_tokens = int(body.get("max_tokens", 256))
        temperature = float(body.get("temperature", 0.0))
        top_k = int(body.get("top_k", 1))
        seed = int(body.get("seed", 42))
        continue_rounds = int(k1_opts.get("auto_continue_rounds", self.auto_continue_max_rounds))

        t0 = time.perf_counter()
        first_s = None
        full_text = ""
        last_timings: dict[str, Any] = {}
        finish_reason = "stop"
        cur_prompt = prompt

        for round_idx in range(continue_rounds + 1):
            payload = {
                "prompt": cur_prompt,
                "id_slot": route_info["slot_id"],
                "cache_prompt": use_cache,
                "stream": True,
                "n_predict": max_tokens,
                "temperature": temperature,
                "top_k": top_k,
                "seed": seed,
            }
            chunks: list[str] = []
            meta = None
            with self._backend_post("/completion", payload) as resp:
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
            seg = "".join(chunks)
            full_text += seg
            if meta:
                last_timings = meta.get("timings") or {}
                stop_type = meta.get("stop_type", "eos")
                finish_reason = "length" if stop_type == "limit" else "stop"
            if finish_reason != "length" or round_idx >= continue_rounds:
                break
            cur_prompt = cur_prompt + seg

        total_s = time.perf_counter() - t0
        telemetry = {
            "ts": round(time.time(), 2),
            "slot_id": route_info["slot_id"],
            "route_decision": route_info["decision"],
            "router_matched_tokens": route_info["matched_prefix_tokens"],
            "cache_n": last_timings.get("cache_n", 0),
            "prompt_n": last_timings.get("prompt_n", 0),
            "predicted_n": last_timings.get("predicted_n", 0),
            "ttft_s": round(first_s, 4) if first_s is not None else round(total_s, 4),
            "total_s": round(total_s, 4),
            "decode_tps": round(last_timings.get("predicted_per_second", 0.0), 3),
            "draft_n": last_timings.get("draft_n", 0),
            "draft_n_accepted": last_timings.get("draft_n_accepted", 0),
            "prompt_meta": prompt_meta,
            "finish_reason": finish_reason,
        }
        with self._stats_lock:
            self._recent_requests.append(telemetry)
            if len(self._recent_requests) > 50:
                self._recent_requests = self._recent_requests[-50:]

        return {
            "id": f"k1gw-{int(time.time() * 1000)}",
            "object": "chat.completion",
            "created": int(time.time()),
            "model": body.get("model", "qwen3.5-k1-opt"),
            "choices": [
                {
                    "index": 0,
                    "message": {"role": "assistant", "content": full_text},
                    "finish_reason": finish_reason,
                }
            ],
            "usage": {
                "prompt_tokens": (last_timings.get("cache_n", 0) or 0) + (last_timings.get("prompt_n", 0) or 0),
                "completion_tokens": last_timings.get("predicted_n", 0) or 0,
                "cached_tokens": last_timings.get("cache_n", 0) or 0,
            },
            "k1_telemetry": telemetry,
        }

    def stats(self) -> dict:
        with self._stats_lock:
            recent = list(self._recent_requests[-20:])
        return {
            "backend_url": self.backend_url,
            "memory_mb": _read_cgroup_memory_mb(),
            "router": self.router.snapshot(),
            "recent_requests": recent,
        }


def make_handler(engine: K1GatewayEngine):
    class Handler(BaseHTTPRequestHandler):
        def _send_json(self, code: int, obj: dict) -> None:
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(raw)

        def do_OPTIONS(self) -> None:
            self.send_response(204)
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "Content-Type, Authorization")
            self.end_headers()

        def do_GET(self) -> None:
            if self.path == "/health":
                self._send_json(200, {"status": "ok", "backend": engine.backend_url})
            elif self.path == "/k1/stats":
                self._send_json(200, engine.stats())
            elif self.path == "/" or self.path == "/demo":
                ui = Path(__file__).with_name("demo_ui.html")
                if ui.exists():
                    raw = ui.read_bytes()
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html; charset=utf-8")
                    self.send_header("Content-Length", str(len(raw)))
                    self.end_headers()
                    self.wfile.write(raw)
                else:
                    self._send_json(200, {"service": "k1-edge-gateway", "endpoints": ["/health", "/k1/stats", "/v1/chat/completions"]})
            else:
                self._send_json(404, {"error": f"Unknown path: {self.path}"})

        def do_POST(self) -> None:
            if self.path not in ("/v1/chat/completions", "/k1/chat"):
                self._send_json(404, {"error": f"Unknown path: {self.path}"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                result = engine.complete(body)
                self._send_json(200, result)
            except (ValueError, KeyError, json.JSONDecodeError) as exc:
                self._send_json(400, {"error": str(exc)})
            except URLError as exc:
                self._send_json(502, {"error": f"Backend llama-server unreachable: {exc}"})
            except Exception as exc:  # noqa: BLE001
                self._send_json(500, {"error": str(exc)})

        def log_message(self, fmt: str, *args: Any) -> None:
            sys.stderr.write(f"[k1-gateway] {self.address_string()} - {fmt % args}\n")

    return Handler


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="K1 Edge Inference Scheduling Gateway")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8090)
    ap.add_argument("--backend", default="http://127.0.0.1:18080", help="Backend llama-server base URL")
    ap.add_argument("--slots", type=int, default=2, help="Number of llama-server slots (-np)")
    ap.add_argument("--min-match-tokens", type=int, default=64)
    ap.add_argument("--compress-cold", action="store_true", help="Enable cold-start lightweight document compression")
    ap.add_argument("--auto-continue", type=int, default=0, help="Auto-continuation rounds on length truncation")
    args = ap.parse_args(argv)

    engine = K1GatewayEngine(
        backend_url=args.backend,
        n_slots=args.slots,
        min_match_tokens=args.min_match_tokens,
        enable_cold_compression=args.compress_cold,
        auto_continue_max_rounds=args.auto_continue,
    )
    httpd = ThreadingHTTPServer((args.host, args.port), make_handler(engine))
    print(f"K1 Gateway listening on http://{args.host}:{args.port} -> backend {args.backend} (slots={args.slots})", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())

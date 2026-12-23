"""Radix / Longest-Common-Prefix multi-slot router with LRU eviction.

Inspired by SGLang RadixAttention (Zheng et al., NeurIPS 2024) and adapted for
SpacemiT K1 + Qwen3.5 hybrid Gated DeltaNet models where each resident slot holds
its own in-memory recurrent state + KV checkpoints (48 MiB + 32 KiB/tok on 4B).
"""
from __future__ import annotations

import hashlib
import threading
import time
from dataclasses import dataclass, field


@dataclass
class SlotState:
    slot_id: int
    tokens: list[int] = field(default_factory=list)
    doc_fingerprint: str = ""
    last_used_ts: float = 0.0
    hits: int = 0
    total_requests: int = 0


class RadixSlotRouter:
    """Routes incoming tokenized prompts to the llama-server slot with maximum prefix overlap."""

    def __init__(self, n_slots: int = 2, min_match_tokens: int = 64) -> None:
        if n_slots < 1:
            raise ValueError("n_slots must be >= 1")
        self.n_slots = n_slots
        self.min_match_tokens = min_match_tokens
        self._lock = threading.Lock()
        self._slots: list[SlotState] = [SlotState(slot_id=i) for i in range(n_slots)]
        self.stats = {
            "total_routed": 0,
            "prefix_hits": 0,
            "cold_allocations": 0,
            "lru_evictions": 0,
            "estimated_saved_tokens": 0,
        }

    @staticmethod
    def _lcp_len(a: list[int], b: list[int]) -> int:
        limit = min(len(a), len(b))
        for i in range(limit):
            if a[i] != b[i]:
                return i
        return limit

    @staticmethod
    def _fingerprint(tokens: list[int]) -> str:
        prefix = tokens[:256]
        raw = ",".join(str(t) for t in prefix).encode("ascii")
        return hashlib.sha256(raw).hexdigest()[:12]

    def route(self, tokens: list[int]) -> dict:
        """Select optimal slot id for `tokens` and update slot state."""
        with self._lock:
            now = time.monotonic()
            best_slot = -1
            best_lcp = -1
            for st in self._slots:
                if not st.tokens:
                    continue
                lcp = self._lcp_len(st.tokens, tokens)
                if lcp > best_lcp:
                    best_lcp = lcp
                    best_slot = st.slot_id

            decision = "prefix_hit"
            if best_lcp < self.min_match_tokens:
                empty = next((s.slot_id for s in self._slots if not s.tokens), None)
                if empty is not None:
                    best_slot = empty
                    best_lcp = 0
                    decision = "cold_empty_slot"
                    self.stats["cold_allocations"] += 1
                else:
                    lru = min(self._slots, key=lambda s: s.last_used_ts)
                    best_slot = lru.slot_id
                    best_lcp = max(best_lcp, 0)
                    decision = "lru_evict"
                    self.stats["lru_evictions"] += 1
            else:
                self.stats["prefix_hits"] += 1
                self.stats["estimated_saved_tokens"] += best_lcp

            st = self._slots[best_slot]
            st.tokens = list(tokens)
            st.doc_fingerprint = self._fingerprint(tokens)
            st.last_used_ts = now
            st.total_requests += 1
            if decision == "prefix_hit":
                st.hits += 1
            self.stats["total_routed"] += 1

            return {
                "slot_id": best_slot,
                "matched_prefix_tokens": best_lcp,
                "decision": decision,
                "doc_fingerprint": st.doc_fingerprint,
            }

    def snapshot(self) -> dict:
        with self._lock:
            total = self.stats["total_routed"]
            hit_rate = round(self.stats["prefix_hits"] / total, 4) if total else 0.0
            return {
                "n_slots": self.n_slots,
                "min_match_tokens": self.min_match_tokens,
                "hit_rate": hit_rate,
                **self.stats,
                "slots": [
                    {
                        "slot_id": s.slot_id,
                        "cached_tokens": len(s.tokens),
                        "doc_fingerprint": s.doc_fingerprint,
                        "hits": s.hits,
                        "total_requests": s.total_requests,
                    }
                    for s in self._slots
                ],
            }

    def reset(self) -> None:
        with self._lock:
            self._slots = [SlotState(slot_id=i) for i in range(self.n_slots)]
            for k in self.stats:
                self.stats[k] = 0

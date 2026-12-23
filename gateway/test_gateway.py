"""Offline unit tests for K1 Edge Inference Scheduling Gateway."""
from __future__ import annotations

import unittest

from gateway.prompt_optimizer import (
    canonicalize_structured_prompt,
    compact_multi_turn_messages,
    compress_cold_document,
)
from gateway.radix_router import RadixSlotRouter


class TestRadixSlotRouter(unittest.TestCase):
    def test_multi_document_affinity_eliminates_eviction(self) -> None:
        router = RadixSlotRouter(n_slots=2, min_match_tokens=64)
        harbor_prefix = list(range(1, 201))
        summit_prefix = list(range(1001, 1201))

        # 1. Open Harbor -> slot 0 (cold)
        r1 = router.route(harbor_prefix + [501, 502])
        self.assertEqual(r1["slot_id"], 0)
        self.assertEqual(r1["decision"], "cold_empty_slot")

        # 2. Switch to Summit -> slot 1 (cold, does NOT evict Harbor!)
        r2 = router.route(summit_prefix + [601, 602])
        self.assertEqual(r2["slot_id"], 1)
        self.assertEqual(r2["decision"], "cold_empty_slot")

        # 3. Return to Harbor -> routes back to slot 0 with 200-token prefix hit!
        r3 = router.route(harbor_prefix + [599, 600])
        self.assertEqual(r3["slot_id"], 0)
        self.assertEqual(r3["decision"], "prefix_hit")
        self.assertEqual(r3["matched_prefix_tokens"], 200)

        # 4. Return to Summit -> routes back to slot 1 with 200-token prefix hit!
        r4 = router.route(summit_prefix + [699, 700])
        self.assertEqual(r4["slot_id"], 1)
        self.assertEqual(r4["decision"], "prefix_hit")
        self.assertEqual(r4["matched_prefix_tokens"], 200)

        snap = router.snapshot()
        self.assertEqual(snap["prefix_hits"], 2)
        self.assertEqual(snap["lru_evictions"], 0)
        self.assertEqual(snap["estimated_saved_tokens"], 400)


class TestPromptOptimizer(unittest.TestCase):
    def test_canonical_layout_places_static_before_mutable(self) -> None:
        rendered = canonicalize_structured_prompt(
            system_instruction="Answer concisely.",
            static_document="STATIC_MANUAL_BLOCK",
            mutable_state="Ticket: FILTER28",
            question="What is the ticket?",
        )
        self.assertLess(rendered.index("STATIC_MANUAL_BLOCK"), rendered.index("Ticket: FILTER28"))
        self.assertLess(rendered.index("Ticket: FILTER28"), rendered.index("What is the ticket?"))

    def test_cold_document_compression_preserves_needle_entities(self) -> None:
        lines = ["Operations manual header."]
        for i in range(1, 50):
            if i == 25:
                lines.append("Section 25. After the fan test, record inspection ticket FAN28 and voltage 4.85V.")
            else:
                lines.append(f"Section {i:02d}. Inspect the enclosure seals under steady lighting before opening.")
        doc = "\n".join(lines)
        comp, did_comp = compress_cold_document(
            doc,
            question="Which inspection ticket is recorded after the fan test?",
            target_ratio=0.45,
            min_chars_to_compress=500,
        )
        self.assertTrue(did_comp)
        self.assertLess(len(comp), len(doc) * 0.6)
        self.assertIn("FAN28", comp)
        self.assertIn("Operations manual header.", comp)

    def test_rolling_multi_turn_compaction(self) -> None:
        msgs = [{"role": "system", "content": "sys"}]
        for i in range(12):
            msgs.append({"role": "user", "content": f"Question {i}: " + ("x" * 200)})
            msgs.append({"role": "assistant", "content": f"Answer {i}: " + ("y" * 200)})
        compacted = compact_multi_turn_messages(msgs, max_history_chars=2000, keep_recent_turns=4)
        self.assertLess(len(compacted), len(msgs))
        self.assertEqual(compacted[0]["content"], "sys")
        self.assertIn("Earlier conversation summary", compacted[1]["content"])


if __name__ == "__main__":
    unittest.main()

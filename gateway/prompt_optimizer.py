"""Prompt layout canonicalizer, cold-start lightweight compressor, and rolling window manager.

Theoretical foundations:
  - Prompt Cache (Gim et al., MLSys 2024): canonical ordering
      [System Instruction -> Static Document -> Mutable State -> Current Question]
    so mutable fields never invalidate the static prefix checkpoint.
  - LLMLingua-2 (Pan et al., ACL 2024): extractive token/sentence-level compression
    for cold-start long documents to cut CPU prefill latency while preserving entities/codes.
  - StreamingLLM (Xiao et al., ICLR 2024): anchor initial system/context messages +
    recent turns when multi-turn history exceeds the 8k context inflection point.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

# Matches technical identifiers, ticket codes, numbers, dates, voltages, etc.
_ENTITY_RE = re.compile(
    r"\b(?:[A-Z]{2,}[_-]?\d+[A-Z0-9_-]*|\d+(?:\.\d+)?(?:\s?(?:V|mV|A|mA|Hz|MHz|GHz|C|°C|K|mm|cm|bar|RPM|GB|GiB|MB|MiB|KiB|ms|s|%))?)\b"
)
_WORD_RE = re.compile(r"[A-Za-z0-9_]+|[\u4e00-\u9fff]")


@dataclass
class PromptBuildResult:
    rendered_prompt: str
    reordered: bool
    compressed: bool
    original_chars: int
    final_chars: int
    compression_ratio: float


def render_qwen35_chat(
    messages: list[dict[str, str]],
    enable_thinking: bool = False,
) -> str:
    """Render OpenAI messages into Qwen3.5 ChatML format."""
    parts: list[str] = []
    for msg in messages:
        role = msg.get("role", "user")
        content = msg.get("content", "")
        parts.append(f"<|im_start|>{role}\n{content}<|im_end|>\n")
    parts.append("<|im_start|>assistant\n")
    if not enable_thinking:
        parts.append("<think>\n\n</think>\n\n")
    return "".join(parts)


def canonicalize_structured_prompt(
    system_instruction: str,
    static_document: str,
    mutable_state: str,
    question: str,
    enable_thinking: bool = False,
) -> str:
    """Enforce prefix-friendly canonical layout: System -> Static Doc -> Mutable State -> Question."""
    blocks = []
    if static_document.strip():
        blocks.append(static_document.strip())
    if mutable_state.strip():
        blocks.append(mutable_state.strip())
    if question.strip():
        blocks.append(question.strip())
    user_body = "\n".join(blocks)
    messages = []
    if system_instruction.strip():
        messages.append({"role": "system", "content": system_instruction.strip()})
    messages.append({"role": "user", "content": user_body})
    return render_qwen35_chat(messages, enable_thinking=enable_thinking)


def compress_cold_document(
    document: str,
    question: str = "",
    target_ratio: float = 0.55,
    min_chars_to_compress: int = 2400,
) -> tuple[str, bool]:
    """Entity-preserving extractive compression for cold-start long documents.

    Zero external ML dependencies so it runs in <10 ms on K1 CPU while preserving:
      1. First and last anchor lines (title/header + summary/footer)
      2. Lines containing question keywords (lexical overlap)
      3. Lines containing technical codes, numbers, or threshold entities
      4. Deduplicating repeated boilerplate maintenance lines
    """
    if len(document) < min_chars_to_compress or target_ratio >= 0.98:
        return document, False

    lines = [ln.strip() for ln in document.splitlines() if ln.strip()]
    if len(lines) <= 6:
        return document, False

    q_terms = {w.lower() for w in _WORD_RE.findall(question) if len(w) >= 2}
    seen_norm: set[str] = set()
    scored: list[tuple[int, float, str]] = []

    for idx, line in enumerate(lines):
        # Deduplicate boilerplate clauses (strip section numbers before checking)
        norm = re.sub(r"^(?:Section|Step|Record|第)\s*\d+[.:：节]?\s*", "", line, flags=re.I)
        is_dup = norm in seen_norm
        seen_norm.add(norm)

        score = 0.0
        if idx == 0 or idx == len(lines) - 1:
            score += 100.0  # anchor header & tail
        if not is_dup:
            score += 5.0
        else:
            score -= 10.0

        # Entity bonus (codes, numbers, units)
        entities = _ENTITY_RE.findall(line)
        score += min(len(entities), 4) * 3.5

        # Query relevance bonus
        if q_terms:
            l_terms = {w.lower() for w in _WORD_RE.findall(line) if len(w) >= 2}
            overlap = len(q_terms & l_terms)
            score += overlap * 6.0

        scored.append((idx, score, line))

    budget_chars = max(int(len(document) * target_ratio), 600)
    # Pick top-scored lines until budget is met, then restore original document order
    ranked = sorted(scored, key=lambda x: x[1], reverse=True)
    chosen_idx: set[int] = set()
    used = 0
    for idx, _, line in ranked:
        if used + len(line) + 1 <= budget_chars or idx in (0, len(lines) - 1):
            chosen_idx.add(idx)
            used += len(line) + 1

    kept = [line for idx, _, line in scored if idx in chosen_idx]
    compressed = "\n".join(kept)
    if len(compressed) >= len(document):
        return document, False
    return compressed, True


def compact_multi_turn_messages(
    messages: list[dict[str, str]],
    max_history_chars: int = 16000,
    keep_recent_turns: int = 6,
) -> list[dict[str, str]]:
    """StreamingLLM-inspired rolling compaction when conversation exceeds ~8k-token budget."""
    total_chars = sum(len(m.get("content", "")) for m in messages)
    if total_chars <= max_history_chars or len(messages) <= keep_recent_turns + 2:
        return messages

    sys_msgs = [m for m in messages if m.get("role") == "system"]
    non_sys = [m for m in messages if m.get("role") != "system"]
    if len(non_sys) <= keep_recent_turns + 1:
        return messages

    anchor = non_sys[:1]  # keep first user anchor
    recent = non_sys[-keep_recent_turns:]
    middle = non_sys[1:-keep_recent_turns]

    # Compact middle turns into concise bullet digest preserving entities
    bullets = []
    for m in middle:
        role = m.get("role", "user")
        txt = m.get("content", "").strip().replace("\n", " ")
        if len(txt) > 140:
            txt = txt[:137] + "..."
        bullets.append(f"- [{role}] {txt}")
    summary_msg = {
        "role": "system",
        "content": "Earlier conversation summary (compacted to stay within K1 8k budget):\n" + "\n".join(bullets),
    }
    return sys_msgs + [summary_msg] + anchor + recent

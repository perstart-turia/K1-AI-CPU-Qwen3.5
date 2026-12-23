                      
                       
"""scripts/test/compare_variants.py — 两个变体（如 Q4_K_M vs Q4_0、baseline vs 优化版）在同一测试集上的输出一致性。

口径说明（重要，别和 token-id 口径搞混）：
- llama-server 的 /v1/chat/completions **不返回生成 token 的 id**，只给文本（给了 logprobs 时给 token 字符串）。
  所以这里做的是**文本级**一致率，三个指标：
    1) exact        —— 去首尾空白后完全相同（最严格，量化后通常很低，别只看这个数）
    2) prefix_ratio —— 最长公共字符前缀 / 较短文本长度（衡量"从哪开始分叉"，对量化最敏感）
    3) similarity   —— difflib 字符级相似度（0–1，容忍局部插入/删除）
- 若确实需要 token-id 级 agree_rate，用 llama-cli / llama-perplexity 侧采集，
  本脚本不伪造该指标。

用法（在提交包根目录执行）：
    python3 scripts/test/compare_variants.py results/quality/q4_km/predictions.jsonl \
        results/quality/q4_0/predictions.jsonl --out results/quality/agree_km_vs_q4_0.csv
"""

import argparse
import csv
import difflib
import json
import os
import sys

CAT_ORDER = ["factual_qa", "long_context", "code", "multi_turn", "zh_open", "edge_safety"]


def load(path):
    out = {}
    for line in open(path, "r", encoding="utf-8"):
        line = line.strip()
        if not line:
            continue
        r = json.loads(line)
        out[r["id"]] = r
    return out


def prefix_ratio(a, b):
    if not a or not b:
        return 0.0
    lim = min(len(a), len(b))
    i = 0
    while i < lim and a[i] == b[i]:
        i += 1
    return i / lim


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("pred_a", help="变体 A 的 predictions.jsonl（通常作参照，如 Q8_0）")
    ap.add_argument("pred_b", help="变体 B 的 predictions.jsonl（如 Q4_0）")
    ap.add_argument("--out", default="", help="逐条指标 CSV 输出路径")
    args = ap.parse_args(argv)

    A, B = load(args.pred_a), load(args.pred_b)
    ids = [i for i in A if i in B and not A[i].get("error") and not B[i].get("error")]
    missing = [i for i in A if i not in B]
    if missing:
        print("[warn] B 缺少 %d 条：%s" % (len(missing), ", ".join(sorted(missing)[:8])))

    rows, agg = [], {}
    for i in ids:
        ca = (A[i]["content"] or "").strip()
        cb = (B[i]["content"] or "").strip()
        rec = {
            "id": i,
            "category": A[i]["category"],
            "exact": int(ca == cb),
            "prefix_ratio": round(prefix_ratio(ca, cb), 4),
            "similarity": round(difflib.SequenceMatcher(None, ca, cb).ratio(), 4),
            "len_a": len(ca),
            "len_b": len(cb),
        }
        rows.append(rec)
        agg.setdefault(rec["category"], []).append(rec)

    def mean(xs):
        return round(sum(xs) / len(xs), 4) if xs else 0.0

    print("[compare] A=%s\n          B=%s  共同可比条目=%d" % (args.pred_a, args.pred_b, len(rows)))
    print("\n%-14s %4s %8s %10s %10s" % ("category", "n", "exact%", "prefix", "similarity"))
    for cat in CAT_ORDER + [c for c in agg if c not in CAT_ORDER]:
        if cat not in agg:
            continue
        rs = agg[cat]
        print("%-14s %4d %7.1f%% %10.3f %10.3f"
              % (cat, len(rs), 100.0 * mean([r["exact"] for r in rs]),
                 mean([r["prefix_ratio"] for r in rs]), mean([r["similarity"] for r in rs])))
    allrows = rows
    print("%-14s %4d %7.1f%% %10.3f %10.3f"
          % ("ALL", len(allrows), 100.0 * mean([r["exact"] for r in allrows]),
             mean([r["prefix_ratio"] for r in allrows]), mean([r["similarity"] for r in allrows])))

    if args.out:
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8", newline="") as fh:
            wr = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
            wr.writeheader()
            wr.writerows(rows)
        print("\n[compare] 逐条指标已写 %s" % args.out)
    print("\n判读建议：similarity < 0.80 的条目逐条人读，确认是「措辞不同」还是「结论变了」；"
          "prefix_ratio 骤降往往意味着量化影响了第一步推理。")
    return 0


if __name__ == "__main__":
    sys.exit(main())

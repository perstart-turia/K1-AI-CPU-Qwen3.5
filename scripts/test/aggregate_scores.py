                      
                       
"""scripts/test/aggregate_scores.py — 把人工打的分封成报告能用的表。

输入：run_testset.py 生成的 scores.csv（人填了 score_* 四列，0–5 分；must_pass_ok 填 yes/no）。
权重与类别**只从 prompts.jsonl 读**，不在本脚本里重复定义（避免口径两处漂移）。
测试集路径默认按 scripts/test/prompts.jsonl → test_data/prompts.jsonl →
docs/testset/prompts.jsonl → testset/prompts.jsonl 探测，也可用环境变量 TEST_PROMPTS 指定。

计分规则（与 评分表.md 一致）：
1. 单条加权分 = Σ(维度分 × 该条权重)，权重来自 prompts.jsonl 的 scoring.weights；
2. must_pass_ok = no 的条目（关键判分点未过），单条加权分直接封顶 2.0；
3. 类别均分 = 该类别所有有效条目的加权分算术平均；
4. 总体结论按 评分表.md §2 的通过线判定（阈值写在本脚本常量里，改口径要同步改文档）。

用法（在提交包根目录执行）：
    python3 scripts/test/aggregate_scores.py results/quality/q4_0/scores.csv
    python3 scripts/test/aggregate_scores.py results/quality/*/scores.csv --md out.md
"""

import argparse
import csv
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))


def _first_prompts(*cands):
    for p in cands:
        if os.path.exists(p):
            return p
    return cands[0]


PROMPTS = os.environ.get("TEST_PROMPTS") or _first_prompts(
    os.path.join(HERE, "prompts.jsonl"),
    os.path.join(ROOT, "test_data", "prompts.jsonl"),
    os.path.join(ROOT, "docs", "testset", "prompts.jsonl"),
    os.path.join(ROOT, "testset", "prompts.jsonl"),
)

                         
PASS_LINE = {
    "factual_qa": 4.0,
    "long_context": 3.5,
    "code": 3.5,
    "multi_turn": 3.5,
    "zh_open": 3.5,
    "edge_safety": 3.5,
}
OVERALL_PASS = 3.8                 
ZERO_ITEM_ALLOWED = 0                 
BAD_CASE_MAX = 3.0                      
CAT_ORDER = ["factual_qa", "long_context", "code", "multi_turn", "zh_open", "edge_safety"]


def load_meta():
    meta = {}
    for line in open(PROMPTS, "r", encoding="utf-8"):
        line = line.strip()
        if not line:
            continue
        it = json.loads(line)
        meta[it["id"]] = {"category": it["category"], "weights": it["scoring"]["weights"]}
    return meta


def to_float(x):
    try:
        return float(str(x).strip())
    except (TypeError, ValueError):
        return None


def score_one(row, weights):
    dims = {}
    for d in weights:
        v = to_float(row.get("score_" + d))
        if v is None:
            return None, "缺维度 %s" % d
        if not 0 <= v <= 5:
            return None, "维度 %s 分数越界：%s" % (d, v)
        dims[d] = v
    s = sum(dims[d] * weights[d] for d in weights)
    flag = str(row.get("must_pass_ok", "")).strip().lower()
    capped = False
    if flag in ("no", "n", "0", "false", "f", "否"):
        s = min(s, 2.0)
        capped = True
    return round(s, 3), ("must_pass 未过→封顶 2.0" if capped else "")


def aggregate(path, meta):
    rows = list(csv.DictReader(open(path, "r", encoding="utf-8")))
                                                    
    failed = set()
    pred = os.path.join(os.path.dirname(os.path.abspath(path)), "predictions.jsonl")
    if os.path.exists(pred):
        for line in open(pred, "r", encoding="utf-8"):
            line = line.strip()
            if not line:
                continue
            r = json.loads(line)
            if r.get("error"):
                failed.add(r["id"])
    scored, problems, bad = [], [], []
    for row in rows:
        iid = (row.get("id") or "").strip()
        if iid not in meta:
            problems.append("未知 id：%s" % iid)
            continue
        if iid in failed:
            problems.append("%s 请求失败，未参与均分（需重跑后补分）" % iid)
            continue
        s, note = score_one(row, meta[iid]["weights"])
        if s is None:
            problems.append("%s %s" % (iid, note))
            continue
        scored.append({"id": iid, "category": meta[iid]["category"], "score": s,
                       "note": row.get("notes", ""), "cap": note})
        if s < BAD_CASE_MAX:
            bad.append((iid, s, row.get("notes", "")))
    if not scored:
        return None, problems, bad
    per_cat = {}
    for r in scored:
        per_cat.setdefault(r["category"], []).append(r["score"])
    out = {
        "file": path,
        "n_scored": len(scored),
        "overall": round(sum(r["score"] for r in scored) / len(scored), 3),
        "zeros": sum(1 for r in scored if r["score"] == 0),
        "per_cat": {c: round(sum(v) / len(v), 3) for c, v in per_cat.items()},
        "counts": {c: len(v) for c, v in per_cat.items()},
    }
    verdict = []
    for c in CAT_ORDER:
        if c not in out["per_cat"]:
            verdict.append((c, None, "缺失"))
            continue
        ok = out["per_cat"][c] >= PASS_LINE[c]
        verdict.append((c, out["per_cat"][c], "通过" if ok else "未通过"))
    out["verdict"] = verdict
    out["overall_pass"] = (out["overall"] >= OVERALL_PASS and out["zeros"] <= ZERO_ITEM_ALLOWED
                           and all(v[2] == "通过" for v in verdict))
    return out, problems, bad


def fmt(res):
    lines = []
    lines.append("### %s" % res["file"])
    lines.append("")
    lines.append("| 类别 | 条目数 | 均分 | 通过线 | 判定 |")
    lines.append("|---|---|---|---|---|")
    for c, avg, v in res["verdict"]:
        lines.append("| %s | %d | %s | %.1f | %s |"
                     % (c, res["counts"].get(c, 0), "—" if avg is None else "%.2f" % avg,
                        PASS_LINE[c], v))
    lines.append("| **总计** | %d | **%.2f** | %.1f | %s |"
                 % (res["n_scored"], res["overall"], OVERALL_PASS,
                    "通过" if res["overall_pass"] else "未通过"))
    lines.append("")
    return "\n".join(lines)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("scores", nargs="+", help="一个或多个 scores.csv")
    ap.add_argument("--md", default="", help="把 Markdown 表格追加写入该文件")
    args = ap.parse_args(argv)

    if not os.path.exists(PROMPTS):
        print("[agg] 测试集不存在：%s（用环境变量 TEST_PROMPTS 指定）" % PROMPTS, file=sys.stderr)
        return 2
    meta = load_meta()
    blocks = []
    for path in args.scores:
        res, problems, bad = aggregate(path, meta)
        if res is None:
            print("[agg] %s 无有效打分" % path)
            for p in problems[:8]:
                print("  -", p)
            if len(problems) > 8:
                print("  - …其余 %d 项略" % (len(problems) - 8))
            continue
        blk = fmt(res)
        blocks.append(blk)
        print(blk)
        if bad:
            print("badcase（<%.1f 分）共 %d 条：" % (BAD_CASE_MAX, len(bad)))
            for iid, s, note in bad:
                print("  - %-9s %.2f  %s" % (iid, s, (note or "")[:80]))
            print("")
        if problems:
            print("待补齐/异常（%d 项）：" % len(problems))
            for p in problems[:8]:
                print("  -", p)
            if len(problems) > 8:
                print("  - …其余 %d 项略（通常是还没打分，填完 scores.csv 再看）" % (len(problems) - 8))
            print("")
    if args.md and blocks:
        with open(args.md, "a", encoding="utf-8") as fh:
            fh.write("\n".join(blocks) + "\n")
        print("[agg] 已追加 Markdown 到 %s" % args.md)
    return 0


if __name__ == "__main__":
    sys.exit(main())

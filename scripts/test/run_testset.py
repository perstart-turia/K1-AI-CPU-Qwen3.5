                      
                       
"""scripts/test/run_testset.py — 用 llama-server 顺序（并发=1）跑固定测试集。

设计约束（为什么这样写）：
1. **并发严格为 1**：K1 只有一条内存总线、8 个 1.6 GHz 核，任何并发请求都会互相抢带宽，
   既污染质量观测（长 prompt 更容易超时），也会被评审视为取巧。所以这里只有 for 循环，
   没有线程池、没有 asyncio；相邻两条之间默认 sleep 1s 给散热与页缓存留余地。
2. **只用标准库**：板上不一定装 requests，urllib.request 足够。
3. **全量留证**：每条请求的耗时、prompt/gen token 数、原始回复全部落盘，
   这样"结果质量可用"这句话才能回溯到具体输出。
4. **贪心解码**：temperature=0 + 固定 seed，同一模型两次跑出的结果才可比（温度>0 时不可比）。

用法（在提交包根目录执行）：
    python3 scripts/test/run_testset.py --base-url http://127.0.0.1:8080 --tag q4_0-base
    python3 scripts/test/run_testset.py --verify-only            # 只校验测试集本身
    python3 scripts/test/run_testset.py --limit 3 --dry-run      # 冒烟：不发请求

测试集路径：默认在包内按 scripts/test/prompts.jsonl → test_data/prompts.jsonl →
docs/testset/prompts.jsonl → testset/prompts.jsonl 顺序找第一个存在的；也可用 --prompts
或环境变量 TEST_PROMPTS 显式指定。

产物（默认写到 results/quality/<tag>/）：
    predictions.jsonl  每条一条记录（含 content、耗时、token 数）
    scores.csv         人工打分表模板（分数列留空，供人填）
    manifest.json      运行配置 + 汇总统计
"""

import argparse
import csv
import json
import os
import socket
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))


def _first_prompts(*cands):
    """测试集不在本包 scripts/test/ 时，退到包内约定目录；都不存在则返回首选路径供报错。"""
    for p in cands:
        if os.path.exists(p):
            return p
    return cands[0]


DEFAULT_PROMPTS = os.environ.get("TEST_PROMPTS") or _first_prompts(
    os.path.join(HERE, "prompts.jsonl"),
    os.path.join(ROOT, "test_data", "prompts.jsonl"),
    os.path.join(ROOT, "docs", "testset", "prompts.jsonl"),
    os.path.join(ROOT, "testset", "prompts.jsonl"),
)

EXPECTED_COUNTS = {
    "factual_qa": 6,
    "long_context": 6,
    "code": 5,
    "multi_turn": 6,
    "zh_open": 4,
    "edge_safety": 3,
}
REQUIRED_FIELDS = ("id", "category", "lang", "messages", "expect", "scoring")


                                                                              
           
                                                                              
def load_prompts(path):
    items = []
    with open(path, "r", encoding="utf-8") as fh:
        for lineno, line in enumerate(fh, 1):
            line = line.strip()
            if not line:
                continue
            try:
                items.append(json.loads(line))
            except json.JSONDecodeError as exc:
                raise SystemExit("prompts.jsonl 第 %d 行不是合法 JSON：%s" % (lineno, exc))
    return items


def verify_prompts(items, verbose=True):
    problems, counts, seen = [], {}, set()
    if len(items) != 30:
        problems.append("条数为 %d，要求 30 条" % len(items))
    for it in items:
        missing = [f for f in REQUIRED_FIELDS if f not in it]
        if missing:
            problems.append("%s 缺字段 %s" % (it.get("id", "<no id>"), missing))
            continue
        counts[it["category"]] = counts.get(it["category"], 0) + 1
        if it["id"] in seen:
            problems.append("id 重复：%s" % it["id"])
        seen.add(it["id"])
        if it["lang"] not in ("zh", "en"):
            problems.append("%s lang 取值异常：%s" % (it["id"], it["lang"]))
        msgs = it["messages"]
        if not isinstance(msgs, list) or not msgs:
            problems.append("%s messages 为空或不是数组" % it["id"])
            continue
        for m in msgs:
            if m.get("role") not in ("system", "user", "assistant"):
                problems.append("%s 出现非法 role：%r" % (it["id"], m.get("role")))
            if "content" not in m:
                problems.append("%s 某条 message 缺 content" % it["id"])
                                                        
        if it["id"] != "edge-02" and msgs[-1].get("role") != "user":
            problems.append("%s 最后一条不是 user" % it["id"])
        w = it["scoring"].get("weights", {})
        if abs(sum(w.values()) - 1.0) > 1e-6:
            problems.append("%s 评分权重之和不为 1：%r" % (it["id"], w))
    for cat, want in EXPECTED_COUNTS.items():
        got = counts.get(cat, 0)
        if got != want:
            problems.append("类别 %s 有 %d 条，要求 %d 条" % (cat, got, want))
    unknown = set(counts) - set(EXPECTED_COUNTS)
    if unknown:
        problems.append("出现未登记的类别：%s" % sorted(unknown))
    if verbose:
        if problems:
            print("[verify] 失败 %d 项：" % len(problems))
            for p in problems:
                print("  -", p)
        else:
            print("[verify] 通过：%d 条，类别分布 %s，字段完整，权重归一"
                  % (len(items), json.dumps(counts, ensure_ascii=False, sort_keys=True)))
    return problems


                                                                              
        
                                                                              
def _url(base_url):
    return base_url.rstrip("/") + "/v1/chat/completions"


def post_json(base_url, payload, timeout):
    """非流式：返回 (status|None, obj|None, err|None)。"""
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(_url(base_url), data=data, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", "replace")
            status = resp.status
    except urllib.error.HTTPError as exc:
        return exc.code, None, "HTTP %s: %s" % (exc.code, exc.read().decode("utf-8", "replace")[:800])
    except (urllib.error.URLError, socket.timeout, ConnectionResetError, TimeoutError) as exc:
        return None, None, "连接失败：%r" % (exc,)
    if status != 200:
        return status, None, "HTTP %s: %s" % (status, body[:800])
    try:
        return status, json.loads(body), None
    except json.JSONDecodeError:
        return status, None, "响应不是合法 JSON：%s" % body[:300]


def post_stream(base_url, payload, timeout):
    """流式：返回 (status|None, content, usage, ttft_ms, err)。
    逐行读 SSE，第一个非空 delta 的时间即为首 token 时延（不含连接建立）。"""
    payload = dict(payload)
    payload["stream"] = True
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(_url(base_url), data=data, headers={"Content-Type": "application/json"})
    pieces, usage, ttft_ms = [], {}, None
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            status = resp.status
            for raw in resp:
                line = raw.decode("utf-8", "replace").strip()
                if not line.startswith("data:"):
                    continue
                chunk = line[5:].strip()
                if chunk in ("", "[DONE]"):
                    continue
                try:
                    obj = json.loads(chunk)
                except json.JSONDecodeError:
                    continue
                if obj.get("usage"):
                    usage = obj["usage"]
                for ch in obj.get("choices") or []:
                    piece = (ch.get("delta") or {}).get("content")
                    if piece:
                        if ttft_ms is None:
                            ttft_ms = round((time.time() - t0) * 1000, 1)
                        pieces.append(piece)
            return status, "".join(pieces), usage, ttft_ms, None
    except urllib.error.HTTPError as exc:
        return exc.code, "", {}, None, "HTTP %s: %s" % (exc.code, exc.read().decode("utf-8", "replace")[:800])
    except (urllib.error.URLError, socket.timeout, ConnectionResetError, TimeoutError) as exc:
        return None, "", {}, None, "连接失败：%r" % (exc,)


def extract_content(obj):
    """兼容 chat 端点返回；reasoning_content（思考）单独返回，不混进评分文本。"""
    try:
        msg = obj["choices"][0]["message"]
    except (KeyError, IndexError, TypeError):
        return None, None, "choices[0].message 缺失"
    return msg.get("content") or "", msg.get("reasoning_content") or "", None


                                                                              
      
                                                                              
def run_item(args, item):
    """按模式执行一条。scripted：整段 messages 一次发出；
    interactive：脚本里的 assistant 轮逐个用模型自己的真实回复替换（更接近线上多轮）。"""
    turns, usage_all, err = [], {}, None
    ttft_ms = None
    t_start = time.time()

    def one_call(history):
        payload = {
            "messages": history,
            "temperature": args.temp,
            "seed": args.seed,
            "max_tokens": args.max_tokens,
            "stream": False,
        }
        if args.top_k is not None:
            payload["top_k"] = args.top_k
        if args.no_thinking:
            payload["chat_template_kwargs"] = {"enable_thinking": False}
        if args.logprobs:
            payload["logprobs"] = True
            payload["top_logprobs"] = 1
        if args.stream:
                                                  
            payload["stream_options"] = {"include_usage": True}
        if args.model:
            payload["model"] = args.model
        t0 = time.time()
        if args.stream:
            status, content, usage, ttft, perr = post_stream(args.base_url, payload, args.timeout)
        else:
            status, obj, perr = post_json(args.base_url, payload, args.timeout)
            content, usage, ttft = "", {}, None
            if perr is None:
                content, _reasoning, perr = extract_content(obj)
                usage = (obj or {}).get("usage") or {}
        turns.append({"elapsed_ms": round((time.time() - t0) * 1000, 1),
                      "prompt_tokens": (usage or {}).get("prompt_tokens"),
                      "completion_tokens": (usage or {}).get("completion_tokens")})
        return content, usage or {}, ttft, perr

    if args.mode == "scripted":
        content, usage_all, ttft_ms, err = one_call(list(item["messages"]))
        history = list(item["messages"])
    else:
        history, content = [], ""
        for m in item["messages"]:
            if m["role"] == "assistant":
                reply, usage, ttft, perr = one_call(list(history))
                if perr:
                    err = perr
                    break
                if ttft_ms is None:
                    ttft_ms = ttft
                history.append({"role": "assistant", "content": reply})
            else:
                history.append(m)
        if err is None:
            if history and history[-1]["role"] == "user":
                content, usage_all, last_ttft, err = one_call(list(history))
                if ttft_ms is None:
                    ttft_ms = last_ttft
            else:                                 
                content = history[-1]["content"]

    rec = {
        "id": item["id"],
        "category": item["category"],
        "lang": item["lang"],
        "mode": args.mode,
        "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "elapsed_ms": round((time.time() - t_start) * 1000, 1),
        "ttft_ms": ttft_ms,
        "prompt_tokens": (usage_all or {}).get("prompt_tokens"),
        "completion_tokens": (usage_all or {}).get("completion_tokens"),
        "total_tokens": (usage_all or {}).get("total_tokens"),
        "content": "" if err else content,
        "error": err,
        "turns": turns,
    }
    return rec


                                                                              
     
                                                                              
def main(argv=None):
    ap = argparse.ArgumentParser(description="顺序（并发=1）跑固定测试集")
    ap.add_argument("--prompts", default=DEFAULT_PROMPTS, help="测试集路径")
    ap.add_argument("--base-url", default="http://127.0.0.1:8080", help="llama-server 地址")
    ap.add_argument("--model", default="", help="传给 /v1/chat/completions 的 model 字段（llama-server 可忽略）")
    ap.add_argument("--out", default="", help="输出目录（默认 results/quality/<tag>）")
    ap.add_argument("--tag", default="", help="本次运行标签，如 q4_0-base / q8_0-opt")
    ap.add_argument("--mode", choices=("scripted", "interactive"), default="scripted")
    ap.add_argument("--temp", type=float, default=0.0)
    ap.add_argument("--top-k", type=int, default=1)
    ap.add_argument("--seed", type=int, default=1234)
    ap.add_argument("--max-tokens", type=int, default=256)
    ap.add_argument("--sleep", type=float, default=1.0, help="两条之间的冷却秒数")
    ap.add_argument("--timeout", type=float, default=900.0, help="单条超时（秒），长 prompt 要给够")
    ap.add_argument("--stream", action="store_true", help="流式请求（可测首 token 时延）")
    ap.add_argument("--logprobs", action="store_true", help="请求 logprobs（供 compare_variants 参考）")
    ap.add_argument("--no-thinking", action="store_true", help="发 chat_template_kwargs.enable_thinking=false")
    ap.add_argument("--limit", type=int, default=0, help="只跑前 N 条（冒烟用）")
    ap.add_argument("--only", default="", help="只跑指定 id 前缀，逗号分隔，如 fact-,code-01")
    ap.add_argument("--resume", action="store_true", help="跳过 predictions.jsonl 里已成功记录的 id")
    ap.add_argument("--verify-only", action="store_true", help="只校验测试集，不发请求")
    ap.add_argument("--dry-run", action="store_true", help="打印将要发送的请求，不真发")
    args = ap.parse_args(argv)

    if not os.path.exists(args.prompts):
        print("[run] 测试集不存在：%s（用 --prompts 或环境变量 TEST_PROMPTS 指定）" % args.prompts,
              file=sys.stderr)
        return 2
    items = load_prompts(args.prompts)
    problems = verify_prompts(items)
    if args.verify_only:
        return 0 if not problems else 2

    if args.only:
        prefixes = [p.strip() for p in args.only.split(",") if p.strip()]
        items = [it for it in items if any(it["id"].startswith(p) for p in prefixes)]
    if args.limit:
        items = items[: args.limit]
    if not items:
        print("[run] 过滤后无可跑条目")
        return 2

    tag = args.tag or datetime.now().strftime("run-%Y%m%d-%H%M%S")
    out_dir = args.out or os.path.join(ROOT, "results", "quality", tag)
    if not args.dry_run:
        os.makedirs(out_dir, exist_ok=True)
    pred_path = os.path.join(out_dir, "predictions.jsonl")

    done = set()
    if args.resume and os.path.exists(pred_path):
        for line in open(pred_path, "r", encoding="utf-8"):
            line = line.strip()
            if not line:
                continue
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not r.get("error"):
                done.add(r["id"])

    print("[run] tag=%s 条目=%d 模式=%s 并发=1 相邻间隔=%.1fs 输出=%s"
          % (tag, len(items), args.mode, args.sleep, out_dir))
    print("[run] 目标 %s 采样 temp=%s top_k=%s seed=%s max_tokens=%s stream=%s"
          % (args.base_url, args.temp, args.top_k, args.seed, args.max_tokens, args.stream))

    fails, n_ok = [], 0
    t_start = time.time()
    for i, item in enumerate(items, 1):
        if item["id"] in done:
            print("[%2d/%2d] %-9s 跳过（resume）" % (i, len(items), item["id"]))
            continue
        if args.dry_run:
            print("[dry] %-9s %d 条 messages，末条 role=%s，%d 字符"
                  % (item["id"], len(item["messages"]), item["messages"][-1]["role"],
                     sum(len(m["content"]) for m in item["messages"])))
            continue
        rec = run_item(args, item)
        with open(pred_path, "a", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
        if rec["error"]:
            fails.append((item["id"], rec["error"]))
            print("[%2d/%2d] %-9s FAIL %s" % (i, len(items), item["id"], rec["error"][:120]))
        else:
            n_ok += 1
            head = (rec["content"] or "").replace("\n", " ")[:60]
            print("[%2d/%2d] %-9s %6.1fs in=%-5s out=%-4s %s"
                  % (i, len(items), item["id"], rec["elapsed_ms"] / 1000.0,
                     rec["prompt_tokens"], rec["completion_tokens"], head))
        if args.sleep and i < len(items):
            time.sleep(args.sleep)

    total_s = round(time.time() - t_start, 1)

    if args.dry_run:
        print("[dry] 未发送任何请求，也未生成产物目录")
        return 0

                                               
    scores_path = os.path.join(out_dir, "scores.csv")
    if not os.path.exists(scores_path):
        with open(scores_path, "w", encoding="utf-8", newline="") as fh:
            wr = csv.writer(fh)
            wr.writerow(["id", "category", "lang", "score_correctness", "score_completeness",
                         "score_format", "score_language", "must_pass_ok", "notes", "badcase_tag"])
            for it in load_prompts(args.prompts):
                wr.writerow([it["id"], it["category"], it["lang"], "", "", "", "", "", "", ""])

    manifest = {
        "tag": tag,
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "base_url": args.base_url,
        "model_field": args.model,
        "mode": args.mode,
        "concurrency": 1,
        "sleep_s": args.sleep,
        "sampling": {"temperature": args.temp, "top_k": args.top_k, "seed": args.seed,
                     "max_tokens": args.max_tokens, "stream": args.stream,
                     "enable_thinking": not args.no_thinking},
        "prompts_file": os.path.relpath(args.prompts, ROOT),
        "n_requested": len(items),
        "n_ok": n_ok,
        "n_failed": len(fails),
        "total_elapsed_s": total_s,
        "failures": [{"id": i, "error": (e or "")[:400]} for i, e in fails],
    }
    with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, ensure_ascii=False, indent=2)

    print("[run] 完成：成功 %d 条，失败 %d 条，总耗时 %.1fs（并发=1）" % (n_ok, len(fails), total_s))
    for i, e in fails:
        print("  - 失败 %s: %s" % (i, (e or "")[:200]))
    print("[run] 产物目录：%s" % out_dir)
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main())

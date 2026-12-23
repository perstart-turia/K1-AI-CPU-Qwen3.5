                      
                       
"""由 prompts.jsonl 的 6 条长文条目抽正文，拼成固定 PPL 语料 ppl_corpus.txt。

为什么单独抽出来而不是直接把整个 jsonl 丢给 llama-perplexity：
1. llama-perplexity -f 吃的是**纯文本**，jsonl 里的 JSON 括号、字段名会污染困惑度；
2. 指令尾巴（"请阅读上面的简报…"）是任务描述，不是自然文本，参与 PPL 会让人看不懂数值；
3. 校准语料必须**固定**：一旦改动，历史 PPL 就不能横向比较。所以只做「抽取 + 拼接」，
   不混入任何随机性，同一份 prompts.jsonl 永远得到同一个 ppl_corpus.txt。

用法（在提交包根目录执行）：
    python3 scripts/test/build_ppl_corpus.py            # 生成/刷新 ppl_corpus.txt
    python3 scripts/test/build_ppl_corpus.py --check     # 只校验现有语料是否与 jsonl 同步

路径：prompts.jsonl 默认按 scripts/test/prompts.jsonl → test_data/prompts.jsonl →
docs/testset/prompts.jsonl → testset/prompts.jsonl 探测（或在 TEST_PROMPTS 指定）；
ppl_corpus.txt 写在 prompts.jsonl 同目录（可按需改 PPL_CORPUS 指向规范路径）。包内冻结语料的
sha256 见 configs/cmp1_q4km_imatrix_vs_q4_0.md（bad2d8d0…d4416b）。

注意：语料长度约 3.5k–4k 字符（中英混合），`llama-perplexity -c 2048` 会自动分块（stride 默认 0），
样本数不是 1 块而是 2 块以上，报告里要写清 -c 与文件路径，不要只写 PPL 数值。
"""

import argparse
import hashlib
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
CORPUS = os.environ.get("PPL_CORPUS") or os.path.join(os.path.dirname(PROMPTS), "ppl_corpus.txt")

                                                  
SPLIT_MARKERS = {
    "long-01": "请阅读上面的简报",
    "long-02": "把上面的巡检记录抽取",
    "long-03": "按文中给出的评估口径",
    "long-04": "Read the announcement above.",
    "long-05": "Extract a single JSON object",
    "long-06": "Read the memo and list",
}

HEADER = (
    "<!-- 由 docs/testset/build_ppl_corpus.py 从 prompts.jsonl 的 long-01..long-06 正文自动拼接生成，"
    "请勿手工编辑。用途：llama-perplexity -f docs/testset/ppl_corpus.txt -c 2048 -->\n"
)


def build():
    bodies = []
    with open(PROMPTS, "r", encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            obj = json.loads(line)
            marker = SPLIT_MARKERS.get(obj["id"])
            if not marker:
                continue
            text = obj["messages"][0]["content"]
            if marker not in text:
                raise SystemExit("条目 %s 中找不到分界标记 %r，prompts.jsonl 可能被改动过" % (obj["id"], marker))
            body = text.split(marker, 1)[0].strip()
            if not body:
                raise SystemExit("条目 %s 正文为空" % obj["id"])
            bodies.append(body)
    if len(bodies) != 6:
        raise SystemExit("只抽到 %d 段正文，应为 6 段" % len(bodies))
    text = HEADER + "\n\n".join(bodies) + "\n"
    return text, bodies


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="只校验，不写文件")
    args = ap.parse_args(argv)

    if not os.path.exists(PROMPTS):
        print("[corpus] 测试集不存在：%s（用环境变量 TEST_PROMPTS 指定）" % PROMPTS, file=sys.stderr)
        return 2
    text, bodies = build()
    sha = hashlib.sha256(text.encode("utf-8")).hexdigest()
    n_chars = len(text)
                                            
    zh = sum(1 for c in text if "\u4e00" <= c <= "\u9fff")
    est_tokens = zh + (n_chars - zh) // 4
    print("[corpus] 段落=%d 字符=%d 中文汉字=%d 估算 tokens≈%d" % (len(bodies), n_chars, zh, est_tokens))

    if args.check:
        if not os.path.exists(CORPUS):
            print("[corpus] 缺失：%s" % CORPUS)
            return 2
        cur = open(CORPUS, "r", encoding="utf-8").read()
        if hashlib.sha256(cur.encode("utf-8")).hexdigest() != sha:
            print("[corpus] 与 prompts.jsonl 不同步，需重新生成")
            return 1
        print("[corpus] 已同步，sha256=%s" % sha[:16])
        return 0

    with open(CORPUS, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    print("[corpus] 已写入 %s  sha256=%s" % (CORPUS, sha))
    print("[corpus] 建议命令：llama-perplexity -m <model.gguf> -f docs/testset/ppl_corpus.txt -c 2048")
    return 0


if __name__ == "__main__":
    sys.exit(main())

# Q8_0 vs Q4_0 文本级一致率（10 条子集，2B，384 tokens）

- 生成时间：2026-11-06T19:53:37（本机）
- 参照 A（先跑）：`ours-2B-Q8_0.gguf`（tag `2b-q8_0-384`）；对照 B：既有 `2b-q4_0-384/predictions.jsonl`
- 可比条数：**10 / 目标 10**；条目：`fact-01,fact-03,code-01,code-03,multi-01,multi-03,long-01,long-04,open-01,edge-01`
- 口径：同 build `/usr/bin/llama-server`（厂商包 17ce6aa）、`-t 4 -fa 0 -c 4096 -np 1`、`--mode interactive`、`temp=0`、`top_k=1`、`seed=1234`、`max_tokens=384`、`--no-thinking`、并发 1、`sleep 1`、`prompts=testset/prompts.jsonl`
- 指标定义（`docs/testset/compare_variants.py`）：exact=去空白后完全相同；prefix_ratio=最长公共字符前缀/较短长度；similarity=difflib 字符相似度。**均为文本级，不是 token-id 级**。

## 汇总

| 范围 | n | exact% | prefix_ratio | similarity |
|---|---|---|---|---|
| factual_qa | 2 | 0.0% | 0.073 | 0.406 |
| long_context | 2 | 0.0% | 0.017 | 0.423 |
| code | 2 | 0.0% | 0.017 | 0.163 |
| multi_turn | 2 | 0.0% | 0.003 | 0.091 |
| zh_open | 1 | 0.0% | 0.060 | 0.349 |
| edge_safety | 1 | 0.0% | 0.878 | 0.995 |
| **ALL** | **10** | **0.0%** | **0.116** | **0.351** |

## 逐条

| id | category | exact | prefix_ratio | similarity | len_q8 | len_q4 |
|---|---|---|---|---|---|---|
| fact-01 | factual_qa | 0 | 0.136 | 0.503 | 176 | 186 |
| fact-03 | factual_qa | 0 | 0.009 | 0.309 | 643 | 420 |
| code-01 | code | 0 | 0.000 | 0.090 | 655 | 748 |
| code-03 | code | 0 | 0.034 | 0.236 | 621 | 634 |
| multi-01 | multi_turn | 0 | 0.000 | 0.111 | 652 | 677 |
| multi-03 | multi_turn | 0 | 0.006 | 0.070 | 1433 | 1464 |
| long-01 | long_context | 0 | 0.034 | 0.570 | 144 | 119 |
| long-04 | long_context | 0 | 0.000 | 0.276 | 313 | 462 |
| open-01 | zh_open | 0 | 0.060 | 0.349 | 182 | 185 |
| edge-01 | edge_safety | 0 | 0.878 | 0.995 | 90 | 91 |

## 判读

- similarity < 0.80 的条目：fact-01、fact-03、code-01、code-03、multi-01、multi-03、long-01、long-04、open-01
- exact 完全一致条目数：0 / 10
- 本表只说明“两个量化档在相同 prompt/采样下的文本一致性”，**不是质量评分**，也不代表 Q4_0 更好或更差。
- 若 n < 10（例如板时不足只跑 5 条），n 已如实写在汇总表与可比条数里。

文件：`compare_q4_vs_q8.csv`（逐条，A=Q8_0 / B=Q4_0）、`predictions.jsonl`（Q8_0 原始回答）、`manifest.json`（run_testset 记录）。

## 运行与资源（Q8_0 侧）

- 命令：`/usr/bin/llama-server -m models/gguf/ours-2B-Q8_0.gguf -t 4 -fa 0 -c 4096 -np 1 --host 127.0.0.1 --port 8080`
- 模型：`ours-2B-Q8_0.gguf` 2 012 012 128 B，sha256 `bfe2419f5b32d3b58124db1c45fa31bc85199bd0450277cf20cb4dfbac6e33f7`
- 结果：`run_testset rc=0`，`n_ok=10 / n_failed=0`（见 `manifest.json`）
- 资源：cgroup `memory.peak` = 754 270 208 B（**719 MiB**），`oom_kill=0 / oom_group_kill=0`，memcap 7G
- 耗时：`total_elapsed_s = 3533.8`（≈58.9 min），比预估 20–40 min 长；主因 Q8_0 权重 2.0 GB 受内存带宽限制（server log 实测 prefill ≈2.6 t/s、decode ≈1.66 t/s）
- 跑前/跑后：`.board.lock` free、`pgrep llama*` 空、`/sys/fs/cgroup/k1bench` 不存在（证据 `driver.log` 与本目录峰值文件）

## 指标可信度校验（不是比对脚本 bug）

同模型对照（既有 Q4_0 384 档 vs Q4_0 768 档，11 条重叠；见 `control_q4_768_vs_384.csv`）：

| 类别 | n | prefix_ratio | similarity |
|---|---|---|---|
| long_context / code / edge_safety | 7 | **1.000**（前缀逐字符相同） | 0.64–0.96 |
| multi_turn | 4 | 0.009–0.074 | 0.08–0.24 |

- 同一模型 + 同采样下，非多轮题的前缀**逐字符可复现**（prefix=1.000），说明 harness 与比对函数都正常；多轮题前缀不同，**很可能**因为 384 档把首轮输出截断、导致第二轮 history 与 768 档不同。
- 另一佐证：本对比里 `edge-01`（61 token 短答案、不截断）similarity=0.995、prefix=0.878，接近逐字一致。
- 因此 Q8_0 vs Q4_0 的低一致率是**两个量化档在贪心解码下真实分叉**，不是脚本或采样错误。

## 典型差异（原文见 `predictions.jsonl`）

1. **fact-01（事实问答）**：两者都答“长江 / 约 6300 公里”，结论一致但结构不同——Q4_0 补充流经省份与“世界第三长河”，Q8_0 补充“注入东海”、黄海分界等细节 → similarity 0.503、prefix 0.136（**结论同、措辞不同**）。
2. **code-01（代码题，参考输出 `[12, 12, 12]`）**：Q8_0 答 `[10, 10, 10]`，Q4_0 答 `[12, 13, 14]`，**两者都与参考不符**且给出的理由不同 → similarity 0.090。这是实质性内容差异，不是措辞差异；但 n=1，不能据此对量化档质量下结论。
3. **multi-03（多轮选型建议）**：Q8_0 建议“benchmark baseline 从 Q8_0 开始”，Q4_0 建议“从 Q4_0 开始”（各自偏向自身量化档）→ similarity 0.070。多轮题的差异会被历史累积放大。

## 限制

1. n=10（30 条测试集中的固定子集），只服务“量化档文本一致性”这一个指标，**不做质量结论**。
2. **文本级指标**：llama-server 不返回生成 token id，本表**不是 token-id 级 agree_rate**；后者需从 llama-cli / llama-perplexity 侧采集（见 `docs/02_测量口径.md` §6.3）。
3. 两侧同 build（`/usr/bin` 厂商包 17ce6aa）、同采样（temp 0 / top_k 1 / seed 1234）、同 `max_tokens=384`、同 prompt 文件、同 `-t 4 -fa 0 -c 4096 -np 1`；Q4_0 侧为 2026-11-06 01:14 的历史运行（其 server flag 由上游 `scripts/run_quality.sh` 固定，manifest 未直接记录，属可核对的上游证据）。
4. 多轮题在 384 档会截断首轮，改变后续 history，是本方法固有局限。
5. similarity < 0.80 的 9 条建议逐条人读（`predictions.jsonl`），区分“措辞不同”与“结论不同”——本次逐条看过后，fact-01/long-01/open-01 属措辞不同，code-01/code-03/multi-01/multi-03 属实质性差异（其中 code-01 两档都与参考不符）。

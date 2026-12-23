# 测试数据（test_data/）

本目录是报告所用输入文本的随包副本：固定测试集、评分表、TTFT 输入、长上下文六档素材，以及两份按确定性规则重建的 `phase1_M/L` 输入。共 16 个数据文件加 1 个生成脚本 `make_phase1_inputs.py`，全部为项目自建，不含第三方版权文本与真实个人信息（人名/工牌号/颜色/日期均为虚构）。

## 1. 文件清单

| 包内路径 | 字节 | 用途与生成 |
|---|---|---|
| `docs/testset/prompts.jsonl` | 53,013 | 固定测试集本体，30 条，一行一个 JSON 对象；6 类：factual_qa 6 / long_context 6 / code 5 / multi_turn 6 / zh_open 4 / edge_safety 3。人工撰写 |
| `docs/testset/评分表.md` | 14,153 | 5 分制维度、must_pass 规则、六类通过线、总分门槛 ≥ 3.80 |
| `docs/testset/ppl_corpus.txt` | 6,583 | PPL（llama-perplexity -f）与 imatrix --chunks 的固定输入 |
| `models/gguf/ttft_prompt_512.txt` | 2,949 | TTFT 短请求输入，538 token（文件名 "512" 是标签，见 §4） |
| `tests/longctx_tier_1k.txt` | 4,676 | 1k 档填充文本 |
| `tests/longctx_tier_2k.txt` | 9,476 | 2k 档填充文本 |
| `tests/longctx_tier_4k.txt` | 19,076 | 4k 档填充文本；`phase1_M.txt` 的填充部分 |
| `tests/longctx_tier_6k.txt` | 28,676 | 6k 档填充文本 |
| `tests/longctx_tier_8k.txt` | 38,276 | 8k 档填充文本 |
| `tests/longctx_tier_10k.txt` | 47,876 | 10k 档填充文本；`phase1_L.txt` 的填充部分 |
| `tests/longctx_question.txt` | 250 | 三条 needle 的提问，运行时以 `\n\n` 追加在填充文本之后 |
| `tests/longctx_facts.json` | 3,925 | 六档事实源：target_tokens（1k–10k）、target_chars、3 条 needles、评分口径 |
| `tests/longctx_text.txt` | 1,393 | 填充文本底稿 |
| `tests/quality_cases.jsonl` | 18,165 | 10 条最小质量集；`results/quality/` 四个无后缀 tag 的输入 |
| `tests/phase1_M.txt` | 19,328 | 常规窗口输入（-c 8192），3,549 token；脚本重建（§3） |
| `tests/phase1_L.txt` | 48,128 | 最长上下文输入（-c 16384），8,701 token；脚本重建（§3） |
| `make_phase1_inputs.py` | 1,196 | 上述两份输入的确定性生成器（仅标准库） |

## 2. SHA-256

下列值对包内文件本身计算（路径相对 `test_data/`）：

```
04118ec6aed335cab924be29d4e4131ceffbfe96f02ec91af0fa9ca7f9adcab2  docs/testset/prompts.jsonl
dc579ff4e4719157a90cc3b158823702fcb840cd5c79cf8f3d50b34de3e3f86a  docs/testset/评分表.md
bad2d8d0a133bd58387c9682d81bfc0fd330d43370fe9a6ad24013df68d4416b  docs/testset/ppl_corpus.txt
b5006875149f5ac5b77c8f79675479892191a42ea83098ff1cd1bd0c40964b71  models/gguf/ttft_prompt_512.txt
032176ea379b333107c136ec601dd6470970e14a7b93b9ce92a1b8a61cb84fa2  tests/longctx_tier_1k.txt
07849e8010289087df7fc351703b9e6a61f46f33bd2c1668ef7aabe56fb93012  tests/longctx_tier_2k.txt
fab8715de026b31dd4f8825dc32c12bd6b2914fdb23cf31e961ad94263e30b84  tests/longctx_tier_4k.txt
76cbe6d37d3057daa228d5f40eadf872c1f5d78e44a83e2eedd49577b0f97907  tests/longctx_tier_6k.txt
5ea5a871e8209a646c728a1bd13f00c18ea9063238951a4a637578f3904c9131  tests/longctx_tier_8k.txt
0eab68fb38ec5a6128e600171e491db15de77d57cad324afe9cbdd8118f42b77  tests/longctx_tier_10k.txt
403c40455c63f4b42990ddfbd891054462e8a14ab85cbf2e081854295ad7f7c3  tests/longctx_question.txt
cf710844f00a730b9e4863ab83d1f7cea21d80237797550a56f20a96c26b3b06  tests/longctx_facts.json
c35fef491b56834af7b641ce18f31dd08c5f3a6f11ee8fe6a1b43cf3bc55b617  tests/longctx_text.txt
7ef8d71873f53b56c2554cb509a3066eb2ba6c1cd74e388a9784346ca2c73821  tests/quality_cases.jsonl
cf13e6b79ae09b3d7e30b111fa55cb2ea0a758e983eadefdc6563c342a69e23c  tests/phase1_M.txt
c683fee11c6934947c8c1ffd648dfe192cd0e1057e6eb541ce0e718606a4c96e  tests/phase1_L.txt
63363d692b33a3ecb5105ed52ce6c63c53e198546194f5aab7458252869ede88  make_phase1_inputs.py
```

## 3. phase1_M/L 重建

这两份输入只在板端生成过（`/root/k1llm/tests/`），未回传到工作区；构造规则确定，可在包内逐字节复现：

```
phase1_M.txt = tests/longctx_tier_4k.txt  + "\n\n" + tests/longctx_question.txt
phase1_L.txt = tests/longctx_tier_10k.txt + "\n\n" + tests/longctx_question.txt
```

分隔符 `\n\n` 来自运行侧 `ctx + "\n\n" + prompt`（填充文本不含末尾提问）。

运行：

```bash
cd test_data
python3 make_phase1_inputs.py
```

脚本每次运行都重新断言字节数与 SHA-256，不符即打印 FAIL 并以非零退出，不落盘。

| 文件 | 字节 | SHA-256 | 板端 manifest 记载 | 结论 |
|---|---|---|---|---|
| `tests/phase1_M.txt` | 19,328 | cf13e6b79ae09b3d7e30b111fa55cb2ea0a758e983eadefdc6563c342a69e23c | 19328 / cf13e6b7…9e23c（[../results/summary/config.md](../results/summary/config.md)） | 吻合 |
| `tests/phase1_L.txt` | 48,128 | c683fee11c6934947c8c1ffd648dfe192cd0e1057e6eb541ce0e718606a4c96e | 48128 / c683fee1…4c96e（同上） | 吻合 |

## 4. token 数与文件名不符

- `ttft_prompt_512.txt` 实测 538 token（[../results/raw_logs/board_export/final_ub128/ttft/ttft.jsonl](../results/raw_logs/board_export/final_ub128/ttft/ttft.jsonl) 的 `prompt_tok`），文件名 "512" 是标签，不是 token 数。
- `longctx_tier_*.txt` 文件名里的 1k/2k/4k/6k/8k/10k 是 `longctx_facts.json` 的 `target_tokens` 标签（1000–10000），不是实际 token 数。E-input 扫描的完整输入（填充 + `\n\n` + 提问）实测 token：1k→973、2k→1,831、4k→3,549、6k→5,267、8k→6,980、10k→8,701（[../results/raw_logs/longctx_scan.log](../results/raw_logs/longctx_scan.log) 的 prompt eval 行）。
- `phase1_M.txt`（tier_4k + 提问）3,549 token；`phase1_L.txt`（tier_10k + 提问）8,701 token。
- 持续生成的输入是 `phase1_sustain.txt`，926 token（[../results/raw_logs/board_export/final_ub128/sustained_decode/sustain.jsonl](../results/raw_logs/board_export/final_ub128/sustained_decode/sustain.jsonl) 的 `prompt_tok`），未随包。它不等于 973 token 的 1k 档输入，不要把两者互换。

## 5. 未随包提供

| 项 | 说明 |
|---|---|
| `tests/phase1_sustain.txt` | 持续生成输入（926 token），工作区无生成脚本与完整 prompt 文本，无法确定性重建；926 只能由 sustain.jsonl 的 `prompt_tok` 自证 |
| `tests/quality_cases.rubric.md` | 判分细则，含明文口令示例，不入包；10 条最小集判定见 [../results/quality/scores_summary.md](../results/quality/scores_summary.md) |
| `tests/longctx_说明.md` | 含明文口令示例，不入包 |
| `tests/_build_longctx.py`、`tests/run_longctx.py` | 素材生成器与长上下文运行器，运行侧在板端；产物（六档文本）与事实源（longctx_facts.json）已随包 |

板端路径与本包对应（日志里的 `/root/k1llm/...` 不是笔误，只是布局不同）：`/root/k1llm/testset/ttft_prompt_512.txt` → `models/gguf/ttft_prompt_512.txt`；`/root/k1llm/testset/prompts.jsonl` → `docs/testset/prompts.jsonl`；`/root/k1llm/tests/phase1_M.txt`、`phase1_L.txt` → `tests/` 同名；`/root/k1llm/tests/longctx_tier_*.txt` → `tests/` 同名。

# 结果与原始证据（results/）

本目录是报告《K1_Qwen3.5-2B_4B 性能测试报告（终版）》（[../docs/K1_Qwen3.5-2B_4B_性能测试报告_终版.pdf](../docs/K1_Qwen3.5-2B_4B_性能测试报告_终版.pdf)）的数字回溯层，报告每个数字都能定位到产生它的 CSV / JSONL / 日志 / peak.env。文件均从工作区原样复制（未转码、未重排、未补数），共 191 个文件（含本文件），约 0.79 MiB。

## 1. 目录总览

| 子目录 | 文件数 | 内容 |
|---|---|---|
| `csv/` | 12 | 各专题汇总 CSV（逐次值、标准差、峰值内存） |
| `raw_logs/` | 130 | 板端原始 stdout 日志、逐次 JSONL、cgroup memory.peak、监控采样、哈希转存 |
| `quality/` | 40 | 质量集聚合表、逐条分数/预测、badcase、Q8_0 文本级比对 |
| `summary/` | 8 | 对照表、最终方案总表、冻结配置、产物台账、内存/稳定性、包完整性 |

## 2. 报告章节 → 证据

| 报告章节 | 证据（包内路径） |
|---|---|
| §3 功能完整性：部署与转换 | `raw_logs/deploy_env.txt`、`raw_logs/env_snapshot.json`、`raw_logs/deploy_smoke_*.json`、`csv/board_export/00_env.csv`、`raw_logs/board_export/optimization/wp0_raw/board/hashes.txt`、`summary/量化产物台账.md` |
| §4 测量方法与基线定义 | `summary/config.md`、`summary/对照表.md`（口径脚注） |
| §5 基线测量结果 | `csv/bench.csv`（label=base-v）、`csv/bench_ab.csv`（参数口径） |
| §6 量化方案 | `csv/bench_ours.csv`、`csv/bench.csv`（base-ours-km / opt-ours-q4_0）、`summary/对照表.md`、`summary/final_summary.md` |
| §7 执行分块：Prefill 与首 token | `csv/ttft.csv`、`raw_logs/board_export/final_ub128/ttft/ttft.jsonl`、`raw_logs/key_experiment_4B_ub128_vs_ub512/raw_logs/`、`csv/board_export/ttft_2pt.csv`、`summary/config.md` |
| §8 基础优化完成度 | `csv/board_export/longkv_decode.csv` |
| §9 长上下文性能 | `raw_logs/longctx_scan.log`、`csv/board_export/longctx_10k.csv`、`csv/mem_ctx.csv`、`csv/board_export/edepth.csv`、`csv/board_export/prefill_curve.csv` |
| §10 固定测试集质量 | `quality/`（全部）、`csv/ppl.csv` |
| §11 工程实现与复现 | `summary/artifact_manifest.md`、`raw_logs/board_export/optimization/wp0_raw/board/hashes.txt` |

各证据文件对应的板端原始路径见 §3。

## 3. 原路径 → 包内路径

csv/（12 个）：

| 包内路径 | 原工作区路径 |
|---|---|
| `csv/bench_ours.csv` | `results/bench_ours.csv` |
| `csv/bench.csv` | `results/bench.csv` |
| `csv/bench_ab.csv` | `results/bench_ab.csv` |
| `csv/ttft.csv` | `results/ttft.csv` |
| `csv/ppl.csv` | `results/ppl.csv` |
| `csv/mem_ctx.csv` | `results/mem_ctx.csv` |
| `csv/board_export/edepth.csv` | `results/board_export/edepth.csv` |
| `csv/board_export/prefill_curve.csv` | `results/board_export/prefill_curve.csv` |
| `csv/board_export/ttft_2pt.csv` | `results/board_export/ttft_2pt.csv` |
| `csv/board_export/longctx_10k.csv` | `results/board_export/longctx_10k.csv` |
| `csv/board_export/longkv_decode.csv` | `results/board_export/longkv_decode.csv` |
| `csv/board_export/00_env.csv` | `results/board_export/00_env.csv` |

`csv/bench_ab.csv` 只有表头 + 1 行（BASE-V 的 2B Q4_0 样本），作用是记录 `base-v` 行参数（threads=4, fa=0, batch=2048, ubatch=512, n_prompt=512, n_gen=128, n_rep=3），即 base-v 不是全默认参数；完整行在 `csv/bench.csv`。

raw_logs/（130 个）单文件：

| 包内路径 | 原工作区路径 | 内容 |
|---|---|---|
| `raw_logs/longctx_scan.log` | `results/longctx_scan.log` | E-input 六档扫描日志，图 5 与 §9 六档衰减的数据源 |
| `raw_logs/deploy_env.txt` | `results/deploy_env.txt` | 板端环境指纹（dpkg 版本、两个 Q4_0 产物 sha256） |
| `raw_logs/env_snapshot.json` | `results/env_snapshot.json` | 环境快照 |
| `raw_logs/deploy_smoke_ours-2B-Q4_0-c8192-t4.json` | `results/deploy_smoke_ours-2B-Q4_0-c8192-t4.json` | 2B 部署冒烟 |
| `raw_logs/deploy_smoke_ours-4B-Q4_0-c8192-t4.json` | `results/deploy_smoke_ours-4B-Q4_0-c8192-t4.json` | 4B 部署冒烟 |
| `raw_logs/board_export/optimization/wp0_raw/board/hashes.txt` | `results/board_export/optimization/wp0_raw/board/hashes.txt` | 板端 sha256sum/md5sum 转存；含 4B Q4_K_M 唯一完整 sha256 |

整棵子树：

| 包内路径 | 原工作区路径 | 文件数 |
|---|---|---|
| `raw_logs/board_export/final_ub128/` | `results/board_export/final_ub128/` | 86 |
| `raw_logs/key_experiment_4B_ub128_vs_ub512/` | `交付资料-chat/03_关键实验_4B_ub128_vs_ub512/` | 38 |

两棵子树内部保持原相对路径与文件名。

`raw_logs/board_export/final_ub128/raw/` 命名：`{HHMMSS}_{实验}_{模型}_{配置}[_r{n}].log` + 同名 `_peak.env`。实验 smoke/ttft/lc/lcq/sustain；模型 2B/4B；配置 B=-ub 512、O=-ub 128。共 36 组（72 个文件）。

四个专题 JSONL：`ttft/ttft.jsonl`（12 条）、`long_context/lc_perf.jsonl`（12 条）、`long_context/lc_quality.jsonl`（4 条）、`sustained_decode/sustain.jsonl`（4 条）。

quality/（40 个）：

聚合与结论（12 个 Markdown）：`aggregate_2b_30.md`、`aggregate_4b_30.md`、`aggregate.md`、`aggregate_2b_768.md`、`aggregate_4b_768.md`、`aggregate_768_dual.md`、`aggregate_30_dual.md`、`scores_summary.md`、`badcases.md`、`质量结论_2b_30条_供报告.md`、`质量结论_4b_30条_供报告.md`、`质量结论_供报告.md`。

8 个标准 tag 目录，每个含 `scores.csv`（逐条分数）、`manifest.json`（运行元数据）、`predictions.jsonl`（逐条输出）：

| tag 目录 | 题目集 | 条数 | max_tokens | 用途 |
|---|---|---|---|---|
| `2b-q4_0/`、`2b-q4_k_m/` | `tests/quality_cases.jsonl` | 10 | 256 | 对照一小样本（§6.5） |
| `4b-q4_0/`、`4b-q4_k_m/` | `tests/quality_cases.jsonl` | 10 | 384 | 同上（4B） |
| `2b-q4_0-384/`、`4b-q4_0-384/` | `testset/prompts.jsonl` | 30 | 384 | §10 正式 30 条 |
| `2b-q4_0-768/`、`4b-q4_0-768/` | `testset/prompts.jsonl` | 11 | 768 | §10 768 复测 |

`2b-q8_0-384/`（4 个文件：`compare_summary.md`、`compare_q4_vs_q8.csv`、`control_q4_768_vs_384.csv`、`manifest.json`）是 §10 末的 Q8_0 文本级一致率，非质量分。

tag 语义来自各自 `manifest.json` 的 `prompts_file`/`n_requested`/`sampling.max_tokens`，不是猜测。`manifest.json` 的 `model_field` 为空，tag 与具体 gguf 的对应依赖命名（见 `quality/scores_summary.md` §0）。

summary/（8 个）：

| 包内路径 | 原工作区路径 |
|---|---|
| `summary/对照表.md` | `results/对照表.md` |
| `summary/final_summary.md` | `results/final_ub128/summary/final_summary.md` |
| `summary/config.md` | `results/final_ub128/manifest/config.md` |
| `summary/量化产物台账.md` | `results/量化产物台账.md` |
| `summary/稳定性与内存合规.md` | `results/稳定性与内存合规.md` |
| `summary/artifact_manifest.md` | `results/artifact_manifest.md` |
| `summary/final_ub128/ttft/summary.md` | `results/final_ub128/ttft/summary.md` |
| `summary/final_ub128/long_context/screen_summary.md` | `results/final_ub128/long_context/screen_summary.md` |

拆分规则：汇总稿与台账进 `summary/`，原始日志/JSONL/peak.env 进 `raw_logs/`。`summary/final_ub128/ttft/summary.md` 是 `csv/ttft.csv` 第 4–5 行 `source_log` 列指向的文件。

## 4. 统计口径

- 峰值内存：`peak_mb`/`peak_bytes` 来自 cgroup `memory.peak`（memcap.sh 采集），`_peak.env` 是读数转存（peak_bytes/peak_mb/oom_kill/oom_group_kill/memcap）。它与 JSONL 里的 `peak_rss_mb`（进程 RSS）不是同一口径。8 GB 合规判断用 peak_mb（memory.peak），不用 RSS。`csv/bench_ours.csv`、`csv/mem_ctx.csv` 的 `peak_mb` 列同此。
- TTFT：`ttft_ms` 是日志估算分量 = `prompt eval time` + `eval time/runs`（首 token 的 eval 时间），不含 load（`load_ms` 单列）。不是请求级 wall-clock 实测（`wall_s` 才含加载与总时长）。12 条逐次值在 `ttft.jsonl`；`csv/ttft.csv` 的 4B 两行有逐次+sd，2B 两行只有均值（转录自 summary.md，derivation 列注明"逐次值与 sd 不在工作区"——2B 的 6 条逐次值其实在 `ttft.jsonl` 里）。
- 重复日志：`raw_logs/key_experiment_4B_ub128_vs_ub512/` 是交接原件，只含 4B。其 `raw_logs/` 18 份与 `peak_env/` 18 份与 `final_ub128/raw/` 的 4B 同名文件逐字节相同（sha256 已核对）；`monitor/` 2 份与 `final_ub128/sustained_decode/` 同名文件逐字节相同。两边都保留：一边板端导出、一边交接目录。
- 模型体积 vs 峰值内存（`summary/对照表.md` 口径脚注）："模型体积" = llama-bench 的 `model_size`（张量本体 MiB），非磁盘文件字节；"峰值内存" = cgroup memory.peak。
- base-v：`csv/bench.csv` 的 `label=base-v` 行加载 unsloth 预量化文件，不是 `ours-*`，不能与对照一的 ours-* 相减。

## 5. SHA-256（关键文件）

| 包内路径 | 字节 | SHA-256 |
|---|---|---|
| `csv/bench.csv` | 11,387 | 1b97b10b3264459797335b66bd9abed302ced150b84916dc1d82a907595821f6 |
| `csv/bench_ours.csv` | 2,732 | 0715857bf3b730d09fcb1b1224de9d9c32fbf6e70647595d99938eedddbee9ec |
| `csv/bench_ab.csv` | 556 | acb59ee8b4c47df65c03a9febe4b7d162557c33cad32266c3d232431c03fa23a |
| `csv/ttft.csv` | 1,690 | 098cc5412e36115f1a51859ffc6a3a9ccf223c015bb2ed7645731de2e09a28e3 |
| `csv/ppl.csv` | 246 | bf17b55bfcf0bb0bafd3b7ae3df4f9fc68c0db48d25b9036781998f3f9a6398f |
| `csv/mem_ctx.csv` | 1,003 | eeafef553fc5878bc42cfb8cc51521e1ef33f31ec1e5c6f0a8d42c5cc5c39552 |
| `raw_logs/board_export/final_ub128/ttft/ttft.jsonl` | 13,447 | 9e718ec5cb03bf48e3a30a6c297a19ed1c1571c78f2a6530054bcad8f5a1b2a3 |
| `raw_logs/board_export/final_ub128/long_context/lc_perf.jsonl` | 13,464 | be2f2228bcf8558de23b1061c86959e8ecf0da198c9cf437e23fccc8f77649dd |
| `raw_logs/board_export/final_ub128/long_context/lc_quality.jsonl` | 4,486 | 5c1e333d98477b87e57d033d22a56a6a36c632a3e4717fe67faaf8be8bcae7cf |
| `raw_logs/board_export/final_ub128/sustained_decode/sustain.jsonl` | 4,514 | b03429d033025fbb62a4d949c26cf336c812ebe8fc075bf702f0039221e5b052 |
| `raw_logs/longctx_scan.log` | 49,800 | e6da4669d49eaa7b1d3c7e006af0b84426077d51b4945978b0a3bd4e0ad9c184 |
| `raw_logs/board_export/optimization/wp0_raw/board/hashes.txt` | 1,288 | ea9cdcb417f4105726c6fd0a111b8bbb9bef2abb390cc8f487cf4b7b172454b7 |
| `raw_logs/deploy_env.txt` | 912 | fa3a16490da3730843c7f22886440fc6639f1b42216cab5bbd730b0a17aff8f7 |
| `summary/config.md` | 1,901 | f587aca2489ee6add4ab2d0b3fe53618683a9c0b6bb8dbdf4f6391d43c0ce7bb |
| `summary/final_summary.md` | 3,712 | f4fb7b6028284e249c2cb667a9e727b688268cc624f105190cb25a7d96809dec |
| `summary/对照表.md` | 3,210 | 640f5ba3b69da79e3844ecf9e32e1722290a7abdd9b30333b142e5c370d6975f |

## 6. 未随包提供

| 项 | 原因 |
|---|---|
| `results/board_export/board_full/`（473 文件）、`results/package_extra/`（73 文件） | 与 `board_export/` 顶层重复，只留去重后的原始记录。§10 Q8_0 文本级一致率所需比对文件已摘出到 `quality/2b-q8_0-384/` |
| `results/board_export/batchA_tables.md` | UTF-16 LE，正文含本机绝对路径；数值与 csv/ 重叠 |
| `results/quality/_score_work/`、`results/quality/_mapping.md` | 打分脚本与派生映射；逐条分数/预测已随包 |
| `models/gguf/*.gguf`、`models/official/*.safetensors`、`models/gguf/chunks/` | 模型权重（GB 级），不入包 |
| SSH 私钥、口令样例、`upload_board.py`、`wait_remote.ps1`、`__pycache__/`、旧提交包 | 安全与体积 |

数据边界：

- PPL 的原始 perplexity 日志未回传，`csv/ppl.csv` 的 log 列给出板端路径，是本包唯一证据。
- GGUF 权重不入包，sha256 只能核对台账记录值（`summary/量化产物台账.md`、`raw_logs/board_export/optimization/wp0_raw/board/hashes.txt`），不能在本包内重算。
- 持续生成输入 `phase1_sustain.txt`（926 token）未回传且无法确定性重建，见 [../test_data/README.md](../test_data/README.md)。

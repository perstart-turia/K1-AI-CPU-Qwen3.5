# docs/ 目录说明

本目录存放正式报告（决赛版 PDF + 配图）与模型转换/部署说明（PDF）。报告的原始数据与逐数字回溯在 [../results/README.md](../results/README.md)，共享前缀复用数据在 [../results/finals_prefix/实验数据说明.md](../results/finals_prefix/实验数据说明.md)，测试输入在 [../test_data/README.md](../test_data/README.md)，脚本在 `../scripts/`，冻结配置在 `../configs/`。

## 文件

| 文件 | 说明 |
|---|---|
| `K1_Qwen3.5-2B_4B_性能测试报告_决赛版.pdf` | 决赛版性能测试报告（摘要、测量口径、两组对照、长上下文、质量、共享前缀复用拓展、复现与结论） |
| `模型转换与部署说明.pdf` | 模型转换、量化与部署说明 |
| `figs/` | 报告图 2–8 的 7 个 PDF，见下表 |

## figs/

| 文件 | 报告图 | 内容 |
|---|---|---|
| `figs/fig2_design_space.pdf` | 图 2 | 设计空间 |
| `figs/fig3_throughput.pdf` | 图 3 | 两组对照的吞吐与峰值内存 |
| `figs/fig4_ttft_waterfall.pdf` | 图 4 | 4B TTFT 瀑布（ub512 → ub128） |
| `figs/fig5_longctx_input.pdf` | 图 5 | 输入长度六档的 prefill/decode 衰减 |
| `figs/fig6_depth_ctx.pdf` | 图 6 | 填充深度与开窗内存 |
| `figs/fig7_ops_contrib.pdf` | 图 7 | 算子贡献 |
| `figs/fig8_quality_heatmap.pdf` | 图 8 | 质量六类均分热图 |

## 从报告跳到结果

每个数字到具体 CSV/日志/哈希的逐条映射在 [../results/README.md](../results/README.md)（§3 章节速查、§4 文件 SHA-256、§7 百分比复算）。按章节的粗导航：

| 报告章节 | 结果位置 |
|---|---|
| 摘要 | [../results/csv/bench_ours.csv](../results/csv/bench_ours.csv)、[../results/csv/ttft.csv](../results/csv/ttft.csv)、[../results/quality/aggregate.md](../results/quality/aggregate.md) |
| §3 功能完整性：部署与转换 | [../results/raw_logs/deploy_env.txt](../results/raw_logs/deploy_env.txt)、[../results/summary/量化产物台账.md](../results/summary/量化产物台账.md) |
| §5 基线测量结果 | [../results/csv/bench.csv](../results/csv/bench.csv) |
| §6 量化方案：Prefill 与 Decode 收益 | [../results/csv/bench_ours.csv](../results/csv/bench_ours.csv)、[../results/summary/对照表.md](../results/summary/对照表.md) |
| §7 执行分块：Prefill 与首 token 延迟 | [../results/csv/ttft.csv](../results/csv/ttft.csv)、[../results/summary/final_summary.md](../results/summary/final_summary.md) |
| §8 基础优化完成度：收益归因与适用范围 | [../results/csv/board_export/longkv_decode.csv](../results/csv/board_export/longkv_decode.csv) |
| §9 长上下文性能：衰减、内存与稳定性 | [../results/raw_logs/longctx_scan.log](../results/raw_logs/longctx_scan.log)、[../results/csv/mem_ctx.csv](../results/csv/mem_ctx.csv) |
| §10 功能完整性：固定测试集质量 | [../results/quality/aggregate.md](../results/quality/aggregate.md)、[../results/csv/ppl.csv](../results/csv/ppl.csv)、[../test_data/docs/testset/prompts.jsonl](../test_data/docs/testset/prompts.jsonl) |
| §11 工程实现与复现 | [../results/summary/artifact_manifest.md](../results/summary/artifact_manifest.md)，脚本 `../scripts/`，配置 `../configs/` |

本目录不含 SSH 私钥、口令、`.git`、虚拟环境或模型权重。报告封面含参赛者姓名与队伍名（赛题格式要求）。

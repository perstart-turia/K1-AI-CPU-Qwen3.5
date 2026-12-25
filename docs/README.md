# docs 目录说明

本目录存放性能测试报告、部署说明、技术选型文档与答辩材料。原始实验数据位于 [../results/README.md](../results/README.md)，全阶段实验汇总位于 [../results/summary/final_summary.md](../results/summary/final_summary.md)，统一部署配置位于 [../configs/final_deploy.env](../configs/final_deploy.env)。

## 文档列表

| 文件 | 说明 |
|---|---|
| `K1_Qwen3.5-2B_4B_性能测试报告_决赛版.pdf` | 性能测试正式报告，包含测量口径、基线对照、长上下文、质量评测与复现路径 |
| `模型转换与部署说明.pdf` | 模型下载、转换、量化与部署操作手册 |
| [优化方案与技术选型.md](优化方案与技术选型.md) | K1 硬件瓶颈分析、全阶段优化方案设计、参考论文与真机否决路线汇总 |
| [答辩讲稿与评委问答.md](答辩讲稿与评委问答.md) | 5 分钟答辩陈述稿与 8 个高频评委问题应答要点 |
| `figs/` | 性能报告配图 2 至图 8 的 PDF 矢量文件 |

## 报告配图索引

| 文件 | 对应图表 | 内容 |
|---|---|---|
| `figs/fig2_design_space.pdf` | 图 2 | 设计空间探索 |
| `figs/fig3_throughput.pdf` | 图 3 | 吞吐与峰值内存对比 |
| `figs/fig4_ttft_waterfall.pdf` | 图 4 | 4B TTFT 变化拆解 |
| `figs/fig5_longctx_input.pdf` | 图 5 | 六档输入长度性能衰减 |
| `figs/fig6_depth_ctx.pdf` | 图 6 | 填充深度与内存占用 |
| `figs/fig7_ops_contrib.pdf` | 图 7 | 算子耗时占比 |
| `figs/fig8_quality_heatmap.pdf` | 图 8 | 六类评测质量热图 |

本目录不包含私钥、口令、虚拟环境或模型权重文件。

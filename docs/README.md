# docs 目录说明

本目录存放正式性能测试报告、模型转换与部署说明、技术选型文档、答辩材料及矢量配图。原始实验数据索引位于 [../results/README.md](../results/README.md)，全阶段实验汇总位于 [../results/summary/final_summary.md](../results/summary/final_summary.md)，统一部署配置位于 [../configs/final_deploy.env](../configs/final_deploy.env)。

## 文档列表

| 文件 | 说明 |
|---|---|
| `K1_Qwen3.5-2B_4B_性能测试报告.pdf` | 性能测试与优化报告，按赛题六大评审指标分章汇总基线、瓶颈分析与实测结果 |
| `模型转换与部署说明.pdf` | 官方模型下载、转换、混合量化、统一部署与复现操作手册 |
| [优化方案与技术选型.md](优化方案与技术选型.md) | K1 硬件瓶颈分析、全阶段优化方案设计、参考论文与真机否决路线汇总 |
| [答辩讲稿与评委问答.md](答辩讲稿与评委问答.md) | 5 分钟答辩陈述稿与 8 个高频评委问题应答要点 |
| `figs/` | 报告配图 PDF 矢量文件 |

## 报告配图索引

| 文件 | 内容 |
|---|---|
| `figs/fig_arch_overview.pdf` | 本地推理系统的请求处理流程 |
| `figs/fig_opt_hierarchy.pdf` | 四层优化做法与适用范围 |
| `figs/fig_gateway_arch.pdf` | 本地调度网关的启动方式与主要功能 |
| `figs/fig_bandwidth_scaling.pdf` | K1 多核内存读取带宽与强开 6 核解码退化对照 |
| `figs/fig_stage_progression.pdf` | 2B 与 4B 全阶段解码速率演进及对比测试 |
| `figs/fig_multislot_ttft.pdf` | 4B 五步跨文档混合序列总等待与切回原手册首字延迟 |
| `figs/fig4_ttft_waterfall.pdf` | 4B 538 token 输入首字延迟拆解 |
| `figs/fig5_longctx_input.pdf` | 973 至 8701 token 六档真实输入长度吞吐变化 |
| `figs/fig6_depth_ctx.pdf` | 上下文深度吞吐保持率与开窗峰值内存线性增长 |
| `figs/fig7_ops_contrib.pdf` | 分块调优核心计算耗时降幅分布 |
| `figs/fig8_quality_heatmap.pdf` | 30 题固定测试集六大类别均分热图 |

本目录不包含私钥、口令、虚拟环境或模型权重文件。

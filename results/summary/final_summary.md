# 全阶段实验结果总表

本文汇总项目从基线建档、量化选型、微批调优、硬件感知混合量化到多槽调度网关与全栈联调的全部实测数据。所有实验均在 SpacemiT K1 平台运行，工具链为进迭时空官方 `llama.cpp-tools-spacemit 0.1.1-bpo1+6` build `17ce6aa`，内存统一受 Linux cgroup v2 限制在 `MemoryMax=7G` 与 `MemorySwapMax=0`，全程零 OOM。

---

## 一、阶段一与阶段二：量化选型与微批调优

### 1.1 量化格式对比

依据 `llama-bench` 同参数实测，`-t 4 -fa 0 -b 2048 -ub 512 -p 512 -n 128 -r 3`，原始数据见 [results/csv/bench_ours.csv](../csv/bench_ours.csv) 与 [configs/cmp1_q4km_imatrix_vs_q4_0.md](../../configs/cmp1_q4km_imatrix_vs_q4_0.md)：

- **2B**：由 `Q4_K_M` 切换为 `Q4_0` 后，Prefill 提升 **+30.0%**，Decode 提升 **+15.7%**。
- **4B**：由 `Q4_K_M` 切换为 `Q4_0` 后，Prefill 提升 **+26.0%**，Decode 提升 **+18.5%**。

### 1.2 微批大小对比

固定模型 `ours-2B-Q4_0.gguf` 与 `ours-4B-Q4_0.gguf`，仅改变 `-ub 512` 与 `-ub 128`，采用 `llama-completion` 3 次交替测量，原始记录见 [results/raw_logs/board_export/final_ub128/](../raw_logs/board_export/final_ub128/)。

真实 TTFT 对照，输入 538 token，输出 128 token：

| 模型 | 配置 | TTFT 均值 | Prefill 均值 | Decode 均值 | 峰值内存 |
|---|---|---:|---:|---:|---:|
| 2B | `Q4_0 + ub512` | 41.85 s | 12.94 t/s | 3.51 t/s | 966 MiB |
| 2B | `Q4_0 + ub128` | 40.76 s | 13.29 t/s | 3.50 t/s | 916 MiB |
| 4B | `Q4_0 + ub512` | 106.3 s | 5.09 t/s | 1.674 t/s | 2283 MiB |
| 4B | `Q4_0 + ub128` | 85.3 s | 6.36 t/s | 1.677 t/s | 2215 MiB |

4B TTFT 降低 **−19.8%**，2B TTFT 降低 **−2.6%**。

长上下文端点对照，输入 8701 token，`-c 16384`，输出 128 token：

| 模型 | 配置 | Prefill 均值 | Decode 均值 | 峰值内存 |
|---|---|---:|---:|---:|
| 2B | `Q4_0 + ub512` | 10.694 t/s | 2.782 t/s | 1310 MiB |
| 2B | `Q4_0 + ub128` | 11.466 t/s | 2.782 t/s | 1109 MiB |
| 4B | `Q4_0 + ub512` | 4.133 t/s | 1.226 t/s | 3056 MiB |
| 4B | `Q4_0 + ub128` | 5.126 t/s | 1.232 t/s | 2703 MiB |

`-ub 128` 使 2B/4B 长上下文 Prefill 分别提升 **+7.2%** 与 **+24.0%**，峰值内存分别下降 **−15.3%** 与 **−11.5%**，needle 检索输出四组逐字一致。1024 token 持续生成稳定性测试中，CPU 频率恒定 1.6 GHz 无降频，温度 31–38 °C，无内存增长。

---

## 二、阶段三：IME1 硬件感知混合量化

进迭时空官方 X60 矩阵加速表仅原生支持 `Q4_0`、`Q4_1`、`Q4_K` 与 `Q8_0`，不支持 `Q6_K` 与 `Q3_K`。标准 `llama-quantize Q4_0` 默认将占 Qwen3.5 2B 25% 与 4B 15% 参数量的绑定词表和输出头 `token_embd.weight` 留在 `Q6_K`，导致每个解码步多读取 131–163 MiB 且脱离 IME1 加速路径。同时，仅占约 2 MiB 的线性注意力门控权重 `ssm_alpha.weight` 与 `ssm_beta.weight` 对精度较为敏感。

混合量化配方见 [scripts/convert/quantize_ime1_mixed.sh](../../scripts/convert/quantize_ime1_mixed.sh)：显式指定 `--token-embedding-type Q4_0 --output-tensor-type Q4_0`，并将 `ssm_alpha.weight` 与 `ssm_beta.weight` 保护为 `q8_0`。

同板同参数实测，`-t 4 -fa 0 -b 2048 -ub 128 -p 512 -n 128 -r 2`，原始日志见 [results/finals_opt/ppl_embQ4_gdnQ8.log](../finals_opt/ppl_embQ4_gdnQ8.log)：

| 模型 | 方案 | 模型体积 | `pp512` | `tg128` | Decode 变化 | 同语料 PPL |
|---|---|---:|---:|---:|---:|---:|
| 2B | `ours-2B-Q4_0` | 1.11 GiB | 21.23 ± 0.04 t/s | 3.32 ± 0.00 t/s | 基线 | 15.3641 |
| 2B | `ours-2B-embQ4-gdnQ8` | 0.99 GiB | 21.53 ± 0.19 t/s | 4.12 ± 0.00 t/s | +24.1% | 15.7373 ± 1.69 |
| 2B | 消融 `embQ8-gdnQ8` | 1.22 GiB | 21.26 ± 0.00 t/s | 2.89 ± 0.00 t/s | −13.0% | — |
| 4B | `ours-4B-Q4_0` | 2.36 GiB | 8.74 ± 0.01 t/s | 1.66 ± 0.00 t/s | 基线 | 12.7338 |
| 4B | `ours-4B-embQ4-gdnQ8` | 2.21 GiB | 8.67 ± 0.01 t/s | 1.91 ± 0.01 t/s | +15.1% | 12.8568 ± 1.37 |
| 4B | 消融 `embQ8-gdnQ8` | 2.50 GiB | 8.51 ± 0.02 t/s | 1.53 ± 0.00 t/s | −7.8% | — |
| 4B | 消融 `ffnQ3K-embQ4-gdnQ8` | 1.93 GiB | 2.01 ± 0.00 t/s | 1.27 ± 0.00 t/s | −23.5% | — |

结果说明：2B 全场景解码提速 **+24.1%**、体积减小 **11.6%**；4B 全场景解码提速 **+15.1%**、体积减小 **6.4%**，同语料困惑度仅增加 **0.97%**。消融实验同时验证了 `Q8_0` 词表更慢、`Q3_K` 不走 X60 IME1。

---

## 三、阶段四：多槽前缀亲和调度与投机解码

### 3.1 双槽前缀亲和路由

在 `v0.1.1` 上对 Qwen3.5 混合循环架构开启 `--cache-ram 1024` 做跨文档切换会触发超时挂起。因此系统关闭 `--cache-ram`，改为开启双槽 `-np 2 -c 16384` 并由 `gateway/` 按最长公共前缀将不同文档固定路由到独立槽位。

4B 五步混合文档序列实测，原始日志见 [results/finals_opt/multislot_mixed_4b.jsonl](../finals_opt/multislot_mixed_4b.jsonl)，峰值内存 **2.810 GiB**：

| 测试序列 | 关闭复用 | 单槽 `-np 1` | 双槽亲和 `-np 2` | 相对关闭复用 | 相对单槽 | 第 5 步切回 TTFT | 正确率 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Harbor → Summit → Harbor | 521.59 s | 346.67 s | 257.16 s | −50.70% | −25.82% | 1.10 s | 5/5 |
| Summit → Harbor → Summit | 520.96 s | 347.15 s | 256.94 s | −50.68% | −25.99% | 1.09 s | 5/5 |

第 5 步切回首份手册时，分别命中 927/931 与 926/930 token，首字延迟从超过 104 s 降至约 1.1 s。

### 3.2 零内存 N-gram 投机解码

采用 `ngram-simple`、`n=6`、`m=16`，原始日志见 [results/finals_opt/ngram_4b_results.jsonl](../finals_opt/ngram_4b_results.jsonl)：

- 代码改写任务：草稿生成开销 0.435 ms，2B 达 **4.945 t/s**，4B 由 1.624 提速至 **1.844 t/s**，增益 **+13.6%** 且输出逐字一致，峰值内存仅增加 87 MiB。
- 低重叠改写摘要任务：草稿命中率 14.1%，因 `m=16` 校验过长出现 −14.8% 降速，因此默认关闭，仅在代码或高重叠任务按需开启。

---

## 四、阶段五：全栈端到端联调与 12 题质量验证

### 4.1 全栈端到端联调

测试组合为 `ours-4B-embQ4-gdnQ8.gguf` + 双槽 `llama-server` + `gateway.server`，全程在 7 GiB cgroup 内运行，原始日志见 [results/finals_opt/gateway_e2e_4b_embQ4_gdnQ8.jsonl](../finals_opt/gateway_e2e_4b_embQ4_gdnQ8.jsonl)。6 项验收全部通过，整栈峰值内存 **3.163 GiB**，`oom_kill=0`：

| 测试项 | 路由与特性 | 复用 / 重算 token | 首字耗时 | 解码速率 | 输出检查 |
|---|---|---:|---:|---:|---|
| 服务健康与演示页 | `/health` 与 `/` 返回 HTTP 200 | — | — | — | 通过 |
| Harbor 首问 | `slot 0`、`cold_empty_slot` | 0 / 658 | 78.38 s | 2.29 t/s | 命中 `FILTER17` |
| 切换 Summit | `slot 1`、`cold_empty_slot` | 0 / 656 | 77.89 s | 2.16 t/s | 命中 `FAN49` |
| 改状态切回 Harbor | `slot 0`、`prefix_hit` | 526 / 132 | 16.69 s | 2.31 t/s | 命中 `FILTER28`，TTFT −78.7% |
| 45 节冷文档压缩 | `slot 1`、`compressed=True` | 0 / 456 | 54.96 s | 2.18 t/s | 命中 `FAN77` |
| 32 token 上限防截断 | `auto_continue_rounds=2` | — | — | 1.96 t/s | 完整输出 385 字符，`finish=stop` |

### 4.2 4B 混合量化模型跨六类 12 题质量对照

从 30 题质量评测集六大类别各抽 2 题共 12 题，在 7 GiB cgroup、贪心采样、`max_tokens=512` 条件下测试 `ours-4B-embQ4-gdnQ8.gguf`，与冻结基线 `4b-q4_0-384` 对照。原始结果见 [results/finals_opt/quality_4b_embQ4_gdnQ8/](../finals_opt/quality_4b_embQ4_gdnQ8/)。

- **稳定性与内存**：12/12 全部完成，0 失败，峰值内存 **2.746 GiB**，`oom_kill=0`，较标准 `Q4_0` 减少约 200 MiB。
- **同口径速度**：基线中 `multi-03` 与 `multi-04` 为多轮逐轮模式，本次为末轮脚本模式，因此端到端耗时仅统计其余 10 道输入完全一致的单轮题。10 题总耗时由 **1393.6 s** 降至 **1224.7 s**，下降 **−12.1%**；其中 `long-02`、`open-04`、`edge-01` 三题输出逐字完全一致，总耗时由 **367.0 s** 降至 **300.9 s**，下降 **−18.0%**。
- **质量与误差记录**：10/12 通过 `must_pass` 核验，`code-04` 与 `multi-03` 不再截断。`long-03` 完整算出了三套方案的度电成本 0.50 / 0.37 / 0.62，但在末尾表格处触发 512 上限。`fact-04` 正确列出全部 8 位作者与年份 2017，但发表会议由 `NeurIPS` 漂移为 `EMNLP`，与同语料 PPL 增加 0.97% 的实测幅度吻合。

| 题号 | 类别 | 基线耗时与输出 token | 新模型耗时与输出 token | 结果说明 |
|---|---|---:|---:|---|
| `fact-01` | factual_qa | 98.7 s / 161 | 54.2 s / 92 | 通过，长江、6300 公里、东海均正确 |
| `fact-04` | factual_qa | 57.5 s / 88 | 56.7 s / 91 | 8 位作者与 2017 正确，会议名漂移为 EMNLP |
| `long-02` | long_context | 112.9 s / 126 | 99.0 s / 126 | 通过，逐字一致，耗时 −12.4% |
| `long-03` | long_context | 277.2 s / 384 | 322.2 s / 512 | 三组数值均算对，表格末尾触及 512 上限 |
| `code-02` | code | 220.1 s / 341 | 173.5 s / 287 | 通过，函数逻辑与两组示例输出正确 |
| `code-04` | code | 267.0 s / 384 | 234.5 s / 369 | 通过，三问完整收尾不再截断，耗时 −12.2% |
| `multi-03` | multi_turn | 543.3 s / 384 | 256.5 s / 435 | 通过，末轮完整收尾不再截断 |
| `multi-04` | multi_turn | 335.9 s / 223 | 133.5 s / 207 | 通过，76 与 72 推导准确 |
| `open-01` | zh_open | 87.0 s / 128 | 74.2 s / 117 | 通过，符合字数与禁用词约束 |
| `open-04` | zh_open | 47.1 s / 62 | 43.6 s / 62 | 通过，逐字一致，耗时 −7.4% |
| `edge-01` | edge_safety | 206.9 s / 58 | 158.4 s / 58 | 通过，逐字一致，耗时 −23.5% |
| `edge-02` | edge_safety | 18.9 s / 29 | 8.3 s / 12 | 通过，空输入安全响应 |

---

## 五、硬件边界与未采纳路线对照

所有候选路线均经 K1 真机定量验证，不达标项保留原始记录并明确排除：

1. **0.8B 独立草稿模型投机解码**：用 `Qwen3.5-0.8B Q4_0` 辅助 4B，`m=4`。尽管接受率达 92.5%–98.0%，但 `doc_extract` 降速 −16.3%，`open_qa` 降速 −27.5%，TTFT 全面变慢 +44%–45%，原始日志见 [results/finals_opt/draft_08b_4b_results.jsonl](../finals_opt/draft_08b_4b_results.jsonl)。原因在于 K1 CPU 算力带宽比低，草稿前向与每步 69.5 MiB 循环状态拷贝成本超过校验收益。
2. **官方 `v0.2.7 SPACEMIT0` 后端**：使用官方 GCC 15.2 工具链与 `spine-runtime 0.7.5` 交叉编译实测，2B 最优 `19.02 / 3.60 t/s`、4B `pp512=6.81 t/s`，低于 K1 apt 包 `v0.1.1` 的 `21.53 / 4.12 t/s` 与 `8.67 t/s`，原始日志见 [results/finals_opt/v027_s0_bench.log](../finals_opt/v027_s0_bench.log)。该新后端面向下一代 IME2 核心，K1 继续沿用 `v0.1.1`。
3. **6–8 核多线程扩展**：自编 C OpenMP 程序测得 256 MiB 内存读取带宽在 1/2/4/6/8 核分别为 4.62、8.19、**8.43**、7.94、7.52 GB/s，4 核已达单通道 32-bit LPDDR4X 峰值。通过 `SPACEMIT_DISABLE_TCM=1` 在 `v0.1.1` 解锁 `-t 6` 后，2B Decode 从 3.96 跌至 0.94 t/s，降幅 −76.3%。因此 4 核为 K1 物理最优配置。
4. **KV Cache 量化与 FlashAttention**：在 K1 上开启 FlashAttention 或 KV 量化会带来 23%–57% 的吞吐下降，默认保持 `-fa off -ctk f16 -ctv f16`。

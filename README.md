# SpacemiT K1 平台 Qwen3.5 本地推理优化与部署

本项目面向进迭时空 SpacemiT K1 8GB 平台，基于官方开源 `llama.cpp` 工具链完成 Qwen3.5-2B-Instruct 与 Qwen3.5-4B-Instruct 的离线转换、量化优化、运行时调优、多槽调度网关实现与全链路评测。最终主力方案采用 `embQ4-gdnQ8` 硬件感知混合量化、`ubatch=128` 微批配置，以及双槽前缀亲和调度网关。所有命令均在仓库根目录执行。

## 运行环境与约束

| 项目 | 配置 |
|---|---|
| 硬件平台 | SpacemiT K1，8 核 X60 1.6 GHz，支持 RVV 1.0 VLEN=256 与 IME1 |
| 操作系统 | Bianbu 2.3，Linux 内核 6.6.63-cloud |
| 推理工具链 | `llama.cpp-tools-spacemit` 0.1.1-bpo1+6，build `17ce6aa` |
| 内存限制 | Linux cgroup v2 强制限制 `memory.max=7G`、`memory.swap.max=0`，全程零 OOM |

主方案直接使用厂商 apt 预编译二进制 `/usr/bin/llama-server` 与 `/usr/bin/llama-completion`，不依赖私改内核。源码级对照实验归档在 [patches/README.md](patches/README.md)。

## 核心优化与实测结论

项目从初赛基线到总决赛按物理瓶颈分阶段迭代，所有结果均在同一 K1 硬件、7 GiB 内存硬限下实测记录，详细数据与原始日志索引见 [results/summary/final_summary.md](results/summary/final_summary.md)。

| 优化阶段 | 方案 | 实测收益 | 适用范围 |
|---|---|---|---|
| 量化格式选型 | `Q4_K_M` 调整为 `Q4_0` | 2B Prefill +30.0%、Decode +15.7%；4B Prefill +26.0%、Decode +18.5% | 全场景通用 |
| 微批分块调优 | `-ub 512` 调整为 `-ub 128` | 4B TTFT −19.8%，8.7k 长上下文 Prefill +24.0%，峰值内存 −11.5% 至 −15.3% | 全场景通用 |
| 硬件感知混合量化 | `embQ4-gdnQ8`：词表与输出头量化为 `Q4_0`，`ssm_alpha`/`ssm_beta` 保护为 `Q8_0` | 2B Decode 再增 +24.1% 至 4.12 t/s、体积 −11.6%；4B Decode 再增 +15.1% 至 1.91 t/s、体积 −6.4%，同语料 PPL 仅增 0.97% | 全场景通用 |
| 多槽前缀亲和网关 | 双槽 `-np 2` 常驻 + LCP/LRU 路由 + 提示词结构化重排 + 冷文档压缩 + 自动续写 | 4B 跨文档切回 TTFT 由 ~104 s 降至 1.10 s，五步混合总等待 −50.7%；全栈峰值内存 3.16 GiB | 多文档、长对话与高重叠任务 |
| 零内存投机解码 | `ngram-simple` | 代码改写场景 2B 达 4.95 t/s、4B 提速 +13.6%，输出逐字一致 | 代码与原文改写场景 |

## 模型准备与量化

官方仓库为 `Qwen/Qwen3.5-2B` 与 `Qwen/Qwen3.5-4B`。模型权重与 GGUF 不随代码仓库分发，校验值记录在 [results/summary/量化产物台账.md](results/summary/量化产物台账.md)。

下载官方权重时必须通过 `--revision` 或环境变量 `MODEL_REVISION` 固定提交版本：

```bash
bash scripts/convert/dl_models.sh --what official --revision <commit_or_tag>
```

在 x86 主机完成 safetensors 到 f16 GGUF 转换，默认排除 MTP/NextN 层：

```bash
bash scripts/convert/convert_pipeline.sh --model 2b --stages convert
bash scripts/convert/convert_pipeline.sh --model 4b --stages convert
```

将 f16 GGUF 拷贝到 K1 开发板后，执行标准量化或主力混合量化：

```bash
# 生成主力 embQ4-gdnQ8 模型
bash scripts/convert/quantize_ime1_mixed.sh models/gguf/Qwen3.5-2B-f16-nomtp.gguf models/gguf/ours-2B-embQ4-gdnQ8.gguf 4
bash scripts/convert/quantize_ime1_mixed.sh models/gguf/Qwen3.5-4B-f16-nomtp.gguf models/gguf/ours-4B-embQ4-gdnQ8.gguf 4

# 如需复现初赛 Q4_0 / Q4_K_M / Q8_0 对照组
bash scripts/convert/convert_pipeline.sh --model 2b --stages imatrix,quant --calib test_data/docs/testset/ppl_corpus.txt
```

## 一键部署与运行

`scripts/deploy.sh` 是统一部署入口，支持 `server`、`cli` 与 `gateway` 三种模式。脚本默认优先查找 `embQ4-gdnQ8` 量化模型，不存在时自动回退到同规格 `Q4_0` 模型，并在 7 GiB cgroup 上限内运行。

```bash
# 仅校验参数与模型，不实际启动
bash scripts/deploy.sh --model 4b --mode gateway --dry-run

# 推荐方式：启动双槽 llama-server 与调度网关，监听 8090 端口并开放网页演示页
bash scripts/deploy.sh --model 4b --mode gateway --port 8090

# 单槽标准服务模式，监听 8080 端口并自动执行冒烟测试
bash scripts/deploy.sh --model 2b --mode server

# 命令行单次推理模式
bash scripts/deploy.sh --model 2b --mode cli --prompt "用一句话解释 RISC-V"
```

也可直接加载统一部署配置 [configs/final_deploy.env](configs/final_deploy.env)：

```bash
set -a; . configs/final_deploy.env; set +a
bash scripts/deploy.sh --model 4b
```

服务启动后可向 `/v1/chat/completions` 发送 OpenAI 兼容请求，在 `gateway` 模式下浏览器访问 `http://<board-ip>:8090/` 即可查看实时延迟、吞吐、缓存命中率与内存占用。

```bash
curl -s http://127.0.0.1:8090/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"用一句话解释 RISC-V"}],"max_tokens":64}'
```

## 评测与单元测试

```bash
# 调度网关离线单元测试
python3 -m unittest -v gateway.test_gateway

# 吞吐基准测试
python3 scripts/test/bench.py --models models/gguf/ours-4B-embQ4-gdnQ8.gguf \
  --threads 4 --fa 0 --batch 2048 --ubatch 128 --ctk f16 --ctv f16 \
  -p 512 -n 128 -r 3 --label embQ4-gdnQ8 --memcap 7G --out results/bench.csv

# 微批与长上下文对照
bash scripts/run/run_ttft_ub_ab.sh
bash scripts/run/run_longctx_ub_ab.sh
bash scripts/run/run_sustain_ub_ab.sh

# 30 题质量测试集
python3 scripts/test/run_testset.py --base-url http://127.0.0.1:8080 \
  --tag 4b-embQ4-gdnQ8 --prompts test_data/docs/testset/prompts.jsonl
```

## 目录结构

```text
.
├── 赛题要求.md
├── configs/            对照配置与统一部署参数 final_deploy.env
├── docs/               正式测试报告 PDF、部署说明 PDF、技术选型与答辩资料
├── gateway/            K1 推理调度网关、网页控制台与单元测试
├── manifests/          文件清单与 SHA-256 校验值
├── patches/            上游源码分析补丁与构建记录
├── results/            原始日志、CSV、质量评测输出与实验汇总
├── scripts/            统一部署、转换量化、基准评测与端到端联调脚本
└── test_data/          固定测试集与长上下文评测输入
```

## 主要文档与数据索引

| 内容 | 路径 |
|---|---|
| 赛题要求 | [赛题要求.md](赛题要求.md) |
| 全阶段实验结果总表 | [results/summary/final_summary.md](results/summary/final_summary.md) |
| 模型量化产物台账 | [results/summary/量化产物台账.md](results/summary/量化产物台账.md) |
| 优化方案与技术选型 | [docs/优化方案与技术选型.md](docs/优化方案与技术选型.md) |
| 答辩讲稿与评委问答 | [docs/答辩讲稿与评委问答.md](docs/答辩讲稿与评委问答.md) |
| 性能测试报告 PDF | [docs/K1_Qwen3.5-2B_4B_性能测试报告_决赛版.pdf](docs/K1_Qwen3.5-2B_4B_性能测试报告_决赛版.pdf) |
| 模型转换与部署说明 PDF | [docs/模型转换与部署说明.pdf](docs/模型转换与部署说明.pdf) |
| 调度网关说明 | [gateway/README.md](gateway/README.md) |
| 统一部署配置 | [configs/final_deploy.env](configs/final_deploy.env) |
| 结果目录总索引 | [results/README.md](results/README.md) |
| 文件完整性校验 | [manifests/SHA256SUMS](manifests/SHA256SUMS) |

## 已知边界与限制

- 官方模型下载脚本要求显式指定 `--revision`，历史初赛下载版本未做补录。
- 实测在 16 GiB 云实例上施加 `MemoryMax=7G` 与 `MemorySwapMax=0` 的 cgroup v2 硬限，内存数据均为内核 cgroup 统计值。
- 厂商 `v0.1.1` 二进制在 `-t 5` 及以上默认触发 `ime.cpp:1704` 断言中止；即便关闭 TCM 绕过断言，实测 6 核解码速率也较 4 核下降 76.3%，因此 K1 固定使用 `-t 4`。
- 文件完整性核验命令：`sha256sum -c manifests/SHA256SUMS`。

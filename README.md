# K1 上的 Qwen3.5 本地推理

在 SpacemiT K1 上用进迭时空 llama.cpp 工具链部署 Qwen3.5-2B-Instruct 与 Qwen3.5-4B-Instruct，提供下载、转换、硬件感知混合量化、一键部署、多槽调度网关与全链路测试脚本。总决赛主力配置为 **IME1 硬件感知混合量化（`embQ4-gdnQ8`）+ `ubatch 128` + 双槽前缀亲和调度网关（`-np 2`）**。

所有命令在仓库根目录执行。

## 环境

推理环境（报告主方案）：

| 项 | 值 |
|---|---|
| 平台 | SpacemiT K1，8×X60 @1.6 GHz，RVV 1.0（VLEN=256）+ IME |
| 系统 | Bianbu 2.3，内核 6.6.63-cloud |
| 工具链 | llama.cpp-tools-spacemit 0.1.1-bpo1+6，build 17ce6aa，IME1 |
| 二进制 | `/usr/bin/llama-server`、`/usr/bin/llama-completion` |

内存限制是 cgroup v2 的 `memory.max=7G`、`memory.swap.max=0`（不是整机 8 GB）。环境记录见 [results/raw_logs/deploy_env.txt](results/raw_logs/deploy_env.txt)。

主方案使用厂商 apt 二进制包，不重新编译推理工具；[patches/](patches/README.md) 里的上游源码实验不参与主方案。

各脚本依赖：

- `deploy.sh`：llama-server（cli 模式需 llama-completion 或 llama-cli）、python3、`scripts/run/memcap.sh`（套 7G cgroup）。不需要 curl。
- `dl_models.sh`：curl、python3。
- `convert_pipeline.sh` / `make_imatrix.sh`：llama.cpp 源码目录（`SRC_DIR`，含 `convert_hf_to_gguf.py` 与 gguf-py）、`llama-quantize`、`llama-imatrix`、python3。
- `bench.py`：llama-bench 在 PATH 中。

## 准备模型

把 GGUF 放入 `models/gguf/`：

```text
models/gguf/
├── ours-2B-Q4_0.gguf
├── ours-2B-Q4_K_M.gguf
├── ours-4B-Q4_0.gguf
└── ours-4B-Q4_K_M.gguf
```

模型权重与 GGUF 不随包分发，需自行准备；字节数与 SHA-256 见 [results/summary/量化产物台账.md](results/summary/量化产物台账.md)。模型在其他目录时传 `--models-dir`，或直接传 `--model /path/to/model.gguf`。从官方权重生成的方法见下文「模型转换与量化」。

## 部署与运行

`deploy.sh` 只校验模型、启动 llama-server、发送一条测试请求，不安装软件、不下载模型。

先检查配置（不启动服务）：

```bash
bash scripts/deploy.sh --model 2b --dry-run
bash scripts/deploy.sh --model 4b --dry-run
```

启动服务：

```bash
bash scripts/deploy.sh --model 2b
```

或 `--model 4b`。默认监听 `127.0.0.1:8080`。脚本会校验模型与 MANIFEST.sha256、生成运行配置和启动脚本（`logs/`）、在 cgroup 上限内启动 llama-server，并发送一条冒烟请求（结果写 `results/deploy_smoke_*.json`）。

发送请求：

```bash
curl -s http://127.0.0.1:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"用一句话解释 RISC-V"}],"max_tokens":64}'
```

CLI 模式：

```bash
bash scripts/deploy.sh --model 2b --mode cli --prompt "用一句话解释 RISC-V"
```

运行参数（deploy.sh 默认值）：

| 参数 | 默认 |
|---|---|
| `--quant` | Q4_0 |
| `--ctx` | 8192 |
| `--threads` | 4 |
| `--batch` / `--ubatch` | 2048 / 128 |
| `--fa` | 0 |
| `--memcap` | 7G |
| `--port` | 8080 |

[configs/final_deploy.env](configs/final_deploy.env) 用同样数值并额外固定 `CTK=f16`、`CTV=f16`（deploy.sh 默认留空，交给二进制默认）。按报告配置启动：

```bash
set -a; . configs/final_deploy.env; set +a
bash scripts/deploy.sh --model 2b
```

本项目按单模型运行，未验证两个模型同时运行的内存需求。

## 模型转换与量化

官方仓库：`Qwen/Qwen3.5-2B`、`Qwen/Qwen3.5-4B`。

下载（需固定 revision）：

```bash
bash scripts/convert/dl_models.sh --what official --revision <commit|tag>
```

必须显式给 `--revision` 或环境变量 `MODEL_REVISION`，否则脚本退出。默认端点为 `hf-mirror.com`，用 `HF_ENDPOINT` 修改。脚本下载后校验文件大小与 sha256。磁盘：2B 约 4.5 GB，4B 约 8.5 GB。

转换（x86 上执行；riscv64 无 torch 轮子）：

```bash
bash scripts/convert/convert_pipeline.sh --model 2b --stages convert
bash scripts/convert/convert_pipeline.sh --model 4b --stages convert
```

Python 依赖见 [requirements.txt](requirements.txt)（转换依赖未全部固定版本）。

imatrix 与量化（把 f16 GGUF 拷到板端后执行）：

```bash
bash scripts/convert/convert_pipeline.sh --model 2b --stages imatrix,quant
bash scripts/convert/convert_pipeline.sh --model 4b --stages imatrix,quant
```

- `--stages` 可取 convert、imatrix、quant 的任意子集。
- 产物已存在且通过校验时跳过；`--force` 重做。
- 默认量化 `Q4_0,Q4_K_M,Q8_0`；只有 K/IQ 量化档使用 imatrix，Q4_0/Q8_0 不传。
- 默认排除 MTP/NextN 层；`--with-mtp` 会改变产物，不属于报告的对照配置。
- 报告用的 imatrix 校准语料是 `test_data/docs/testset/ppl_corpus.txt`；复现时加 `--calib test_data/docs/testset/ppl_corpus.txt`，否则 `make_imatrix.sh` 自动挑选。
- 每阶段写日志，产物校验值写入 `models/gguf/MANIFEST.sha256`。

## 测试与报告

吞吐对照（llama-bench 口径，量化格式选型）：

```bash
python3 scripts/test/bench.py --models models/gguf/ours-2B-Q4_0.gguf \
  --threads 4 --fa 0 --batch 2048 --ubatch 512 --ctk f16 --ctv f16 \
  -p 512 -n 128 -r 3 --label opt-ours-q4_0 --memcap 7G --out results/bench.csv
```

完整命令与结果见 [configs/cmp1_q4km_imatrix_vs_q4_0.md](configs/cmp1_q4km_imatrix_vs_q4_0.md)。

micro-batch 对照（llama-completion 真实 prompt 口径）：

```bash
bash scripts/run/run_ttft_ub_ab.sh
bash scripts/run/run_longctx_ub_ab.sh
bash scripts/run/run_sustain_ub_ab.sh
```

配置、输入路径与结果见 [configs/cmp2_q4_0_ub512_vs_ub128.md](configs/cmp2_q4_0_ub512_vs_ub128.md)。脚本默认从 `models/gguf/` 读模型、从 `test_data/` 读输入，写 `results/final_ub128/`；路径覆盖变量见该配置。历史记录在 `results/raw_logs/board_export/final_ub128/`，脚本不覆盖 `results/csv/` 与 `results/raw_logs/` 中的既有记录。

两组对照各自使用自己的 baseline，收益比例不合并、不相加。

质量测试（需先启动 llama-server）：

```bash
python3 scripts/test/run_testset.py --base-url http://127.0.0.1:8080 \
  --tag q4_0-base --prompts test_data/docs/testset/prompts.jsonl
python3 scripts/test/aggregate_scores.py results/quality/q4_0-base/scores.csv
python3 scripts/test/build_ppl_corpus.py --check
python3 scripts/test/compare_variants.py results/quality/a/predictions.jsonl results/quality/b/predictions.jsonl --out agree.csv
```

测试集在 `test_data/docs/testset/prompts.jsonl`；`run_testset.py` / `build_ppl_corpus.py` 的默认探测路径不含该位置，用 `--prompts` 或 `TEST_PROMPTS` 显式指定。评分规则与原始输出见 [results/quality/](results/quality/)。

## 决赛拓展与总决赛升级（普适提速 + 自研调度网关）

在初赛 `Q4_0 + -ub 128` 与选拔赛单槽前缀复用基础上，总决赛新增三项实测验证的端侧优化与工程组件：

1. **硬件感知分层混合量化（`embQ4-gdnQ8`，100% 全场景普适提速）**：
   - 依据进迭时空官方 X60 矩阵支持表（IME1 仅加速 `Q4_0/Q4_1/Q4_K/Q8_0`，不支持 `Q6_K/Q3_K`），将默认 `Q6_K` 的超大绑定词表/输出头 `token_embd.weight` 改回原生 IME1 `Q4_0`，同时将仅占 0.1%（~2 MiB）的 Gated DeltaNet 敏感门控层 `ssm_alpha/ssm_beta` 保护至原生 IME1 `Q8_0`。
   - **同板同引擎实测**：2B 全场景 Decode **3.32 → 4.12 t/s（+24.1%）**、体积 −11.6%；4B 全场景 Decode **1.66 → 1.91 t/s（+15.1%）**、体积 −6.4%、同语料 PPL 仅 +0.97%（几乎无损）。
   - 量化脚本：[scripts/convert/quantize_ime1_mixed.sh](scripts/convert/quantize_ime1_mixed.sh)
2. **自研 K1 边缘推理调度网关（[gateway/](gateway/)）+ 双槽前缀亲和路由（`-np 2`）**：
   - 零外部依赖 Python 标准库实现，兼容 OpenAI `/v1/chat/completions`，集成多槽 LCP/LRU 路由、自动前置结构化重排、冷文档实体保真压缩、超 8k 滚动摘要、防截断自动续写与内置可视化演示页（`/`）。
   - **4B 真机实测**：多文档切换切回原手册 TTFT 从 **~104s → 1.10s（−99.0%）**，5 步混合总等待 **521.59s → 257.16s（−50.7%）**；全栈合体端到端联调（`ours-4B-embQ4-gdnQ8` + `-np 2` + `gateway/`）全部通过，峰值内存 **3.16 GiB**（稳压 7 GiB cgroup 内，`oom_kill=0`）。
3. **零内存 N-gram 投机解码 + 硬件排雷证据**：
   - 代码改写场景 `ngram-simple` 实现 2B **+41%** / 4B **+13.6%**（0 额外模型，输出逐字一致）；同时保留 0.8B 草稿模型、官方 `v0.2.7 SPACEMIT0` 与 6~8 核内存带宽实测排雷记录。

总决赛一键启动（7 GiB cgroup 内同时拉起双槽 `llama-server` 与调度网关 + 演示页面）：

```bash
bash scripts/deploy_gateway.sh --model 4b --models-dir models/gguf --port 8090
```

- 总决赛增量实验总表：[results/finals_opt/总决赛增量优化实验总表.md](results/finals_opt/总决赛增量优化实验总表.md)
- 选拔赛单槽前缀复用说明：[scripts/finals_prefix/README.md](scripts/finals_prefix/README.md) / [实验数据说明](results/finals_prefix/实验数据说明.md)
- 调度网关文档：[gateway/README.md](gateway/README.md)
- 总决赛冻结配置：[configs/finals_gateway_deploy.env](configs/finals_gateway_deploy.env)

## 相关文件

| 内容 | 路径 |
|---|---|
| 赛题要求 | [赛题要求.md](赛题要求.md) |
| 性能报告（决赛版） | [docs/K1_Qwen3.5-2B_4B_性能测试报告_决赛版.pdf](docs/K1_Qwen3.5-2B_4B_性能测试报告_决赛版.pdf) |
| 转换与部署说明 | [docs/模型转换与部署说明.pdf](docs/模型转换与部署说明.pdf) |
| 总决赛增量优化总表 | [results/finals_opt/总决赛增量优化实验总表.md](results/finals_opt/总决赛增量优化实验总表.md) |
| 总决赛技术调研与论文清单 | [docs/总决赛技术调研与优化方案选型.md](docs/总决赛技术调研与优化方案选型.md) / [核心论文清单](docs/大模型推理加速核心论文清单.md) |
| 总决赛答辩讲稿与问答速查 | [docs/总决赛答辩讲稿与评委问答速查.md](docs/总决赛答辩讲稿与评委问答速查.md) |
| 对照一（量化格式） | [configs/cmp1_q4km_imatrix_vs_q4_0.md](configs/cmp1_q4km_imatrix_vs_q4_0.md) |
| 对照二（ubatch） | [configs/cmp2_q4_0_ub512_vs_ub128.md](configs/cmp2_q4_0_ub512_vs_ub128.md) |
| 最终部署配置 | [configs/final_deploy.env](configs/final_deploy.env) / [总决赛网关配置](configs/finals_gateway_deploy.env) |
| 结果索引 | [results/README.md](results/README.md) |
| 共享前缀复用数据 | [results/finals_prefix/实验数据说明.md](results/finals_prefix/实验数据说明.md) |
| 产物台账 | [results/summary/量化产物台账.md](results/summary/量化产物台账.md) |
| 测试输入说明 | [test_data/README.md](test_data/README.md) |
| 源码补丁 | [patches/README.md](patches/README.md) |
| 文件清单与校验 | [manifests/SHA256SUMS](manifests/SHA256SUMS) |

```text
.
├── 赛题要求.md
├── gateway/            自研 K1 边缘推理调度网关 + 可视化演示界面 + 单元测试
├── configs/            对照配置、初赛与总决赛冻结部署配置
├── scripts/            部署、转换、运行、测试脚本
│   ├── deploy.sh       单服务一键部署
│   ├── deploy_gateway.sh 总决赛全栈一键部署（embQ4-gdnQ8 + 双槽 + 调度网关）
│   ├── convert/        下载、转换、imatrix、量化、IME1 混合量化
│   ├── run/            本地测量与对照运行
│   ├── test/           吞吐、质量、结果分析
│   ├── finals_prefix/  选拔赛共享前缀复用实验脚本
│   └── finals_opt/     总决赛增量优化实测与端到端联调脚本
├── test_data/          固定测试输入
├── results/            原始日志、CSV、质量输出、汇总、选拔赛与总决赛数据
├── docs/               性能测试报告、部署说明、技术调研、论文清单与答辩讲稿
├── patches/            上游源码实验补丁与构建记录（附录级）
└── manifests/          文件清单与校验值
```

## 已知限制

- 官方模型 revision 未记录；下载脚本要求固定 revision，但不能据此补齐历史版本。
- 持续生成的原始 926 token 输入缺失；`test_data/tests/longctx_tier_1k.txt` 为 973 token，不能替代。用 `SUSTAIN_PROMPT` 指定其他输入只能走通流程，不能复现原场景。
- 测试运行在 16 GiB 实例并施加 7 GiB cgroup 上限，未在物理 8 GB 开发板上复测；内存数字是 cgroup 记账值。
- 厂商包 `-t 5` 及以上触发 SIGABRT（`ime.cpp:1704`），必须用 `-t 4`。
- 厂商二进制包对应的公开源码 commit 未获得。

文件完整性校验：`sha256sum -c manifests/SHA256SUMS`

# 对照二：Q4_0 + ubatch 512 vs 128 —— 运行参数（ubatch）选型

> 用途：冻结「ubatch」这一项可量化优化的**对照配置与结果数字**。
> 唯一变量 = **ubatch**（B = 512 / O = 128）；模型文件、线程、批大小、KV、采样、内存口径全部冻结。
> 配置来源：项目工作区 `results/final_ub128/manifest/config.md`（原文）；
> 结果数字：已核实事实，逐项见 §5（百分比为 B→O 的相对变化）。
> 本文件是自包含副本，阅读无需打开工作区路径。

## 1. 模型（同一文件，SHA256 固定）

| 尺寸 | 文件 | sha256 |
|---|---|---|
| 2B | `ours-2B-Q4_0.gguf` | `41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b` |
| 4B | `ours-4B-Q4_0.gguf` | `78d70f6367fc65b468a2fa182a3794a42890342a92363d1068e72196004aa9d7` |

## 2. 冻结配置（B / O 唯一差异 = ubatch）

| 项 | B | O |
|---|---|---|
| ubatch | **512** | **128** |
| `-t` / `-tb` | 4 / 4 | 4 / 4 |
| `-b` | 2048 | 2048 |
| `-fa` | off | off |
| `-ctk` / `-ctv` | f16 / f16 | f16 / f16 |
| 采样 | `--temp 0 --top-k 1 -s 42 --reasoning off -cnv -st --repeat-penalty 1.0` | 同左 |
| 内存 | `MemoryMax=7G / MemorySwapMax=0` | 同左 |
| 输入 | 同一输入文件、同一 seed | 同左 |

窗口映射（`results/final_ub128/manifest/config.md`）：S：`-c 4096`；M：`-c 8192`；L（10k tier）：`-c 16384`；持续生成（1k 输入 + 1024 输出）：`-c 4096`。
生成目标：TTFT `-n 128`；最长上下文性能 `-n 128`；持续生成 `-n 1024`。

## 3. 输入（SHA256 固定）

| 用途 | 文件（板上相对路径） | 字节 | 模板化 token |
|---|---|---|---|
| 短请求 TTFT（S） | `testset/ttft_prompt_512.txt` | 2949 | 538 |
| 常规（M） | `tests/phase1_M.txt` | 19328 | 3549 |
| 最长上下文（L，10k tier） | `tests/phase1_L.txt` | 48128 | ≈8701（"10k"是 tier 标签，实测输入 8701 tok、窗口 16384） |

> 输入文件不保证随包附带：S 输入若存在见 `test_data/models/gguf/ttft_prompt_512.txt`；
> M / L / 持续生成输入的来源与缺失情况见 `test_data/README.md`（工作区原始路径为 `tests/`）。
> 脚本可用 `INPUT_DIR` / `TTFT_PROMPT` / `LONGCTX_PROMPT` / `SUSTAIN_PROMPT` 覆盖路径；
> 输入缺失时脚本会给出明确错误并返回非零。

## 4. 工具链

- `/usr/bin/llama-completion`、`/usr/bin/llama-server`（厂商包 `llama.cpp-tools-spacemit 0.1.1-bpo1+6`，build `17ce6aa`，IME1）
- 运行时 banner：`num_perfer_cores: 4, use_ime1: 1, use_ime2: 0, mem_backend: HPAGE, cpu_mask: f`
- cgroup v2：`MemoryMax=7G` / `MemorySwapMax=0`；全部子实验 rc=0、oom_kill=0
- TTFT 口径 = prefill + 首 token（不含模型加载，加载时间单列）

## 5. 结果（B → O，括号内为 Δ）

| 子实验 | 指标 | 2B | 4B |
|---|---|---|---|
| 实验1 · 真实 TTFT（S 输入 538 tok，`-n 128`，3 对交替） | TTFT 均值 | 41.85 s → 40.76 s（**−2.6%**） | 106.3 s → 85.3 s（**−19.8%**） |
| 实验2 · M 输入 3549 tok（`-c 8192`） | prefill 吞吐 | **+6.5%** | **+22.7%** |
| 实验2 · M 输入 3549 tok | 峰值内存 | **−9.3%** | **−6.2%** |
| 实验2 · L 输入 8701 tok（`-c 16384`） | prefill 吞吐 | **+7.2%** | **+24.0%** |
| 实验2 · L 输入 8701 tok | 峰值内存 | **−15.3%** | **−11.5%** |
| 实验2 · 两档输入 | decode 吞吐 | 无变化 | 无变化 |
| 实验2 · needle 质量 | 输出一致性 | 逐字节一致 | 逐字节一致 |
| 实验3 · 持续生成（1k tier 输入 + `-n 1024`） | 配置与流程 | 见 §6；结果数字见报告正文 | 同左 |

- 2B 的 TTFT −2.6% 一致同向但低于 3% 门槛，按「不构成可量化优化」口径只记录、不宣称。
- 4B TTFT −19.8%、长上下文 prefill +24.0% 为显著收益；decode 无副作用。
- 峰值内存下降来自更小的微批工作集；比例只做同口径横比，不与别的口径相减。

## 6. 复现命令（在提交包根目录执行）

```bash
# 实验1 TTFT（每模型 3 对交替，共 12 次）
bash scripts/run/run_ttft_ub_ab.sh

# 实验2 最长上下文（补 2 对，共 8 次；需先有 L 输入）
bash scripts/run/run_longctx_ub_ab.sh

# 实验3 持续生成（顺序 2B B→O、4B O→B，附温度/频率/负载监控）
bash scripts/run/run_sustain_ub_ab.sh
```

三个脚本共用 `scripts/run/phase1_run.py`（单次测量原语）与 `scripts/run/memcap.sh`（7G cgroup 包装），
默认从包根的 `models/gguf/` 读模型、`test_data/`（找不到再试 `tests/`、`testset/`）读输入、
写 `results/final_ub128/`；模型或输入放在别处时用 `MODEL_DIR` / `INPUT_DIR` 覆盖
（`--help` 有完整环境变量列表）。

## 7. 读数边界

- 本对照全部是 `llama-completion` 的真实 prompt 口径，**不能**与 `cmp1` 的 `llama-bench` pp512/tg128 混表。
- 同长度的 B/O 必须交替执行（A/B 交替），Δ 用相邻差，不用跨天均值相减。
- 输出逐字节一致是本次「质量无退化」的直接证据；质量测试集与文本级一致率另见 `scripts/test/`。

# 最终方案确认 · 冻结配置清单（manifest）

> 生成时间：2026-11-03
> **唯一变量 = ubatch**（B=512 / O=128），其余全部冻结。不套入 FA、K 量化或少线程配置。

## 工具链
- `/usr/bin/llama-completion` / `/usr/bin/llama-server`
- `version: 1 (17ce6aa)`；banner `num_perfer_cores: 4, use_ime1: 1, use_ime2: 0, mem_backend: HPAGE, cpu_mask: f`

## 模型（同一文件，SHA256 固定）
- 2B `ours-2B-Q4_0.gguf` = `41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b`
- 4B `ours-4B-Q4_0.gguf` = `78d70f6367fc65b468a2fa182a3794a42890342a92363d1068e72196004aa9d7`

## 输入（SHA256 固定）
| 用途 | 文件 | SHA256 | 字节 | 模板化 token |
|---|---|---|---|---|
| 短请求 TTFT (S) | `testset/ttft_prompt_512.txt` | `b5006875…64b71` | 2949 | 538 |
| 常规 (M) | `tests/phase1_M.txt` | `cf13e6b7…9e23c` | 19328 | 3549 |
| 最长上下文 (L, 10k tier) | `tests/phase1_L.txt` | `c683fee1…4c96e` | 48128 | ≈8701（**"10k"是 tier 标签，实际输入 8701 tok，窗口 16384**）|
| 持续生成输入 (1k tier) | `tests/longctx_tier_1k.txt` | `032176ea…84fa2` | 4676 | ≈973 |
| needle 问题 | `tests/longctx_question.txt` | `403c4045…7f7c3` | 250 | — |

## 配置 B / O（唯一差异 = ubatch）
| 项 | B | O |
|---|---|---|
| ubatch | **512** | **128** |
| t / tb | 4 / 4 | 4 / 4 |
| b | 2048 | 2048 |
| fa | off | off |
| ctk / ctv | f16 / f16 | f16 / f16 |
| 采样 | `--temp 0 --top-k 1 -s 42 --reasoning off -cnv -st --repeat-penalty 1.0` | 同左 |
| 内存 | `MemoryMax=7G / MemorySwapMax=0` | 同左 |

## 窗口映射
- S：`-c 4096`；M：`-c 8192`；L(10k tier)：`-c 16384`；持续生成(1k 输入+1024 输出)：`-c 4096`

## 生成目标
- TTFT：`-n 128`（若无法固定长度则自然 EOS，记录实际长度）
- 最长上下文性能：`-n 128`；质量：自然 EOS
- 持续生成：`-n 1024`

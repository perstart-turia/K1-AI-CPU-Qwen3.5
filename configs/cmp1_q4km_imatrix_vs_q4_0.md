# 对照一：Q4_K_M（带 imatrix）vs Q4_0 —— 量化格式选型

> 用途：冻结「量化格式选型」这一项可量化优化的**对照配置与结果数字**，供复现者照抄。
> 唯一变量 = **模型文件**（量化档）；其余参数、二进制、内存口径全部相同。
> 数字来源：项目工作区 `configs/final_experiment.md` §2/§5（原始证据为项目工作区
> `results/bench.csv` 的 `base-ours-km` / `opt-ours-q4_0` 行，`-r 3`，含 sd/min/max）。
> 本文件是自包含副本，阅读无需打开工作区路径。

## 1. 产物定义（两侧都是本项目自转产物）

| 组 | 模型 | baseline（Q4_K_M，带 imatrix） | 优化版（Q4_0，legacy 量化表） |
|---|---|---|---|
| G1/G2 | Qwen3.5-2B | `ours-2B-Q4_K_M.gguf` | `ours-2B-Q4_0.gguf` |
| G3/G4 | Qwen3.5-4B | `ours-4B-Q4_K_M.gguf` | `ours-4B-Q4_0.gguf` |

- 产物命名统一 `ours-*`，**必须**是本项目自转；不得用板上下载的 unsloth 预量化文件顶替
  （否则「自行完成量化」与「量化格式选型」两条举证互相矛盾）。
- Q4_K_M 走 K-quant，量化时传 `--imatrix`；Q4_0 用 legacy 量化表，**不传** imatrix
  （传了也会被忽略）。
- imatrix 校准源固定为 `test_data/ppl_corpus.txt`（原工作区 `docs/testset/ppl_corpus.txt`）：
  `sha256 = bad2d8d0a133bd58387c9682d81bfc0fd330d43370fe9a6ad24013df68d4416b`；
  2B/4B 两尺寸用同一份语料，保证量化流程逐项同源。

产物字节与完整 sha256（证据来自板端 `sha256sum` 转存与产物台账，详见 `results/summary/量化产物台账.md`）：

| 文件 | 字节 | sha256 |
|---|---|---|
| `ours-2B-Q4_0.gguf` | 1,202,486,880 | `41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b` |
| `ours-2B-Q4_K_M.gguf` | 1,274,396,480 | `aa7aefc7af3fe5187048795cbdc7cbf0ee99ddb585fa1f8093a0f91bce3b4a50` |
| `ours-4B-Q4_0.gguf` | 2,543,899,136 | `78d70f6367fc65b468a2fa182a3794a42890342a92363d1068e72196004aa9d7` |
| `ours-4B-Q4_K_M.gguf` | 2,708,804,320 | `64e523213a37cf4b04a7019705d9124c57f275b0b2851c2bfb319aa5074ffc54` |

> 产物 GGUF 原件未随包分发（体积合计约 7.7 GB）；包内保留完整的字节数与 SHA-256，
> 复现者可用 `scripts/convert/convert_pipeline.sh` 重新生成后逐一比对。
> `results/summary/对照表.md` 里的 SHA-256 为截断显示，完整值以上表与实际文件为准。

## 2. 冻结参数（全组统一，唯一变量 = 模型文件）

```
-t 4 -fa 0 -b 2048 -ub 512 -ctk f16 -ctv f16 -p 512 -n 128 -r 3
```

| 项 | 值 | 说明 |
|---|---|---|
| `-t` | 4 | K1 上 `-t≥5` 会 SIGABRT（`ime.cpp:1704`），不可改 |
| `-fa` | 0 | 关 flash-attn；与 `-ctv f16` 组合合法（实测 rc=0） |
| `-b` / `-ub` | 2048 / 512 | 批 / 微批（本对照固定 ub=512；ub 的单独对照见 `cmp2_q4_0_ub512_vs_ub128.md`） |
| `-ctk` / `-ctv` | f16 / f16 | KV 不量化 |
| `-p` / `-n` | 512 / 128 | pp512 + tg128（tg128 为带 512 上下文的 decode） |
| `-r` | 3 | 重复 3 次，报告均值与 sd/min/max |
| mmap | 默认开 | 不传 `--no-mmap` / `-mmp 0` |
| cgroup | `MemoryMax=7G` / `MemorySwapMax=0` | 由 `scripts/test/bench.py --memcap 7G` 内部用 `scripts/run/memcap.sh` 套用，**不要**再外层包一层 |
| 工具链 | `llama.cpp-tools-spacemit 0.1.1-bpo1+6`，build `17ce6aa`，IME1 | 同一台板、同一 build |

**A/B 纪律**：交替执行 `base → opt → base → opt …`，Δ% 用同一轮相邻的 opt 减 base；
每组独立进程、独立 cgroup；每组前 `sync + drop_caches(3)`。

## 3. 复现命令（在提交包根目录执行）

```bash
# baseline（Q4_K_M）
python3 scripts/test/bench.py \
  --models models/gguf/ours-2B-Q4_K_M.gguf \
  --threads 4 --fa 0 --batch 2048 --ubatch 512 --ctk f16 --ctv f16 \
  -p 512 -n 128 -r 3 \
  --label base-ours-km --memcap 7G --out results/bench.csv

# 优化版（Q4_0）
python3 scripts/test/bench.py \
  --models models/gguf/ours-2B-Q4_0.gguf \
  --threads 4 --fa 0 --batch 2048 --ubatch 512 --ctk f16 --ctv f16 \
  -p 512 -n 128 -r 3 \
  --label opt-ours-q4_0 --memcap 7G --out results/bench.csv
```

4B 把 `--models` 换成 `models/gguf/ours-4B-*.gguf`；label 不变（2B/4B 靠 CSV 的 `model` 列区分）。
`bench.py` 会在 `--out` 同级目录生成 `env_snapshot.json`（环境与 build 快照）。

## 4. 结果（pp512 = prefill，tg128 = decode；括号内为相对 baseline 的提升）

| 模型 | prefill pp512 (t/s) | decode tg128 (t/s) | 峰值内存 (MiB) |
|---|---|---|---|
| 2B · Q4_K_M（baseline） | 10.0122 | 3.0897 | 2056 |
| 2B · Q4_0（优化版） | **13.0178**（+30.0%） | **3.5760**（+15.7%） | 2074 |
| 4B · Q4_K_M（baseline） | 4.0765 | 1.4425 | 4595 |
| 4B · Q4_0（优化版） | **5.1379**（+26.0%） | **1.7091**（+18.5%） | 4608 |

- 判定门槛：均值提升 ≥3% 且 min 不回退 ≥1%，或 ≥5% 但须标注抖动变大；本对照两项均远超门槛。
- 内存：优化版略高（+18 / +13 MiB，同口径横比），**不宣称**内存收益。

## 5. 读数边界（必须与其它对照区分）

- 本表是 `llama-bench` 口径（pp512 / tg128），**不能**与 `llama-completion` 的真实 prompt 口径
  （538 / 3549 / 8701 token）混表或相减；后者见 `cmp2_q4_0_ub512_vs_ub128.md`。
- 更早的 `base-v` 行是同 CSV 里下载的 unsloth 预量化文件的测量，**不是** `ours-*`，不得与本表混比。
- 质量结论（30 条测试集 + 文本级一致率 + PPL）不在本文件内，见 `scripts/test/` 下工具与报告正文。

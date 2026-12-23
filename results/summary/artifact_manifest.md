# 产物台账（Artifact Manifest）

> 用途：本项目所有 GGUF 产物的**来源 / 版本 / SHA256 / 大小**统一台账，供对照表与报告逐数字回溯。
> 编写纪律：
> 1. 字节数与 sha256 **只能来自实际文件**（本机算得或板上 `ls -l` / `sha256sum` / `quant*.log` / `summary.csv` 转录）；取不到就写「未记录」，**不许编**。
> 2. **同一个量化档有多个文件，不许混用**：自建（`ours-*`）与下载（unsloth）是**不同文件**，字节数与 sha256 各自独立。
> 3. 数字来源写在每行「来源」列，可回溯到 `results/量化产物台账.md`、`results/4B-f16-gguf-selfcheck.md`、`models/gguf/summary.csv`、`docs/11_性能报告_初稿.md` §3.4（转录自 `docs/05` §8.1 板上 `ls -l`）。
> 4. 状态标记：✅ 已核实　⏳ 待回填（board-ops 汇报后补）　⚠️ 仅有字节数、sha256 未记录（需补）。

---

## 1. f16 中间产物（x86 转换机，本项目自建）

| 产物 | 字节数 | 折合 | 参数量 | sha256 | 来源 |
|---|---|---|---|---|---|
| `Qwen3.5-2B-f16-nomtp.gguf` | 3,775,708,768 | 3.516 GiB | 1,881,825,088 | `FD166DC6A6B6C98A6C3DCCE54FAB0C27AA880E3CB3455457FB03B56BEC8BBE78` | `results/量化产物台账.md` §1 |
| `Qwen3.5-4B-f16-nomtp.gguf` | 8,424,393,216 | 7.846 GiB | 4,205,751,296 | `1BA04825026297090BB101D449A00E3E24895DB21AD28FC57AF2E6830CF93E46` | `results/量化产物台账.md` §1；`results/4B-f16-gguf-selfcheck.md` §3 |

- 两文件均带 `--no-nextn`（去掉 MTP/NextN 层），参数量 = 官方 safetensors 去掉视觉塔与 MTP 头后的文本主干（`results/4B-f16-gguf-selfcheck.md` §1）。
- 转换命令与校验见 `results/4B-f16-gguf-selfcheck.md` §2–§5。

---

## 2. 自建量化产物 `ours-2B-*`（K1 板上量化，3 档，已产出）

| 产物 | 字节数 | 折合 | BPW | imatrix | 量化耗时 | sha256 | 来源 |
|---|---|---|---|---|---|---|---|
| `ours-2B-Q4_0.gguf` | 1,202,486,880 | 1.120 GiB | 5.112 | 否（legacy 量化表） | 82 s | `41e5c162fa2e6e01aae1161d8b5c416f06a129e6ecce7836168a3ede65af991b` | `results/量化产物台账.md` §2；`models/gguf/summary.csv` |
| `ours-2B-Q4_K_M.gguf` | 1,274,396,480 | 1.187 GiB | 5.418 | **是**（`docs/testset/ppl_corpus.txt` 校准） | 478 s | `aa7aefc7af3fe5187048795cbdc7cbf0ee99ddb585fa1f8093a0f91bce3b4a50` | 同上 |
| `ours-2B-Q8_0.gguf` | 2,012,012,128 | 1.874 GiB | 8.553 | 否（legacy 量化表） | 62 s | `bfe2419f5b32d3b58124db1c45fa31bc85199bd0450277cf20cb4dfbac6e33f7` | 同上 |

- BPW = `字节数 × 8 / 1,881,825,088`。
- ⏳ **性能待回填**：`results/bench.csv` 里没有 `ours-*` 行（`docs/11` §3.4.1、附录 B-15）；board-ops T4 将实测 ours 四产物（2B/4B × Q4_0/Q4_K_M），label=`base-ours-km` / `opt-ours-q4_0`。
  - **2026-11-05 更新（状态）**：**上面这句已过期** —— `results/bench.csv` 现有 `label ∈ {base-ours-km, opt-ours-q4_0}` 共 **8 行**（4 配置 × pp512/tg128，ts 2026-11-01T23:03:04 ~ 2026-11-02T01:30:56），四个 `ours-*` 产物都已实测；量化选型对照见 `results/对照表.md` §一。**本行未改任何数字**；各产物 sha256 仍以板上 `sha256sum` 为准（见 `results/产物台账_对账.md` §7 R3/R5）。

---

## 3. 自建量化产物 `ours-4B-*`（⏳ 待生成）

| 产物 | 字节数 | 折合 | BPW | sha256 | 状态 |
|---|---|---|---|---|---|
| `ours-4B-Q4_0.gguf` | ⏳ 待回填 | ⏳ | ⏳ | ⏳ | 未生成（`results/量化产物台账.md` §3） |
| `ours-4B-Q4_K_M.gguf` | ⏳ 待回填 | ⏳ | ⏳ | ⏳ | 未生成（同上） |
| `ours-4B-Q8_0.gguf`（可选） | ⏳ 待回填 | ⏳ | ⏳ | ⏳ | 未生成（同上） |

> 预期量级（**推算，非实测，禁止当结论**）：Q4_0 ≈ 2.69 GB、Q8_0 ≈ 4.50 GB（按 4B 文本主干 4,205,751,296 参数推算，`results/量化产物台账.md` §3）。Q4_K_M 未给推算值。
> 生成命令与 imatrix 源见 `configs/final_experiment.md` §3（imatrix 与 2B 完全一致：`docs/testset/ppl_corpus.txt`，sha256 `bad2d8d0…`）。
> board-ops 汇报字节数 + sha256 后回填本表（同时写进 `models/gguf/summary.csv`）。

> **2026-11-05 更新（状态，不改任何数字）**：本节的「未生成」**对 `ours-4B-Q4_0` / `ours-4B-Q4_K_M` 已过期** ——
> ① 两者**已生成并已实测**：`results/bench.csv` 有 `ours-4B-Q4_K_M`（`bench.csv:20-21`）、`ours-4B-Q4_0`（`bench.csv:22-23`）各两行；
> ② 其**字节数与 sha256 已由另一份台账登记**：`results/对照表.md` §二（另有 `交付资料-chat/02_模型结构/模型manifest.md` 的 GGUF 头解析佐证 Q4_0）——
> 本注**不抄这些数字**，避免同一份台账出现第二处副本。
> ③ **本表上表四列仍留「⏳ 待回填」不补**：`models/gguf/summary.csv` 只有 2B 三行、**没有 4B 行**，且工作区无 4B 量化原件 → 4B 的字节/sha 属"转录级"证据，
> 需板上 `sha256sum` 复核后再回填（命令见 `results/产物台账_对账.md` §7 R3）；**`ours-4B-Q8_0` 仍无任何记录，「未生成」的描述继续成立**。
> 逐条对账与算术复核：`results/产物台账_对账.md` §1.3 / §4.10 / §5.2。

---

## 4. 下载 / 预量化产物 unsloth（**非自建**，性能实测所用）

> 这批是 baseline 性能数字（`results/bench.csv`）真正加载的文件，**不是**本项目量化产物。sha256 只有 Q4_K_M 两档被记录过；其余档位字节数来自板上 `ls -l`（转录 `docs/11` §3.4，源 `docs/05` §8.1），**sha256 未记录，需 board-ops 补**。

| 产物 | 字节数 | 折合 | BPW | sha256 | 状态 |
|---|---|---|---|---|---|
| `Qwen3.5-2B-Q4_K_M.gguf` | 1,280,835,840 | 1.193 GiB | 5.445 | `aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223` | ✅（`results/量化产物台账.md` 文首） |
| `Qwen3.5-4B-Q4_K_M.gguf` | 2,740,937,888 | 2.553 GiB | 5.214 | `00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4` | ✅（`results/量化产物台账.md` 文首） |
| `Qwen3.5-2B-Q4_0.gguf` | 1,214,873,856 | 1.131 GiB | 5.165 | ⚠️ 未记录 | 下载文件（`docs/11` §3.4 / `docs/05` §8.1） |
| `Qwen3.5-2B-Q8_0.gguf` | 2,012,012,800 | 1.874 GiB | 8.553 | ⚠️ 未记录 | 下载文件（同上） |
| `Qwen3.5-4B-Q4_0.gguf` | 2,583,221,408 | 2.406 GiB | 4.914 | ⚠️ 未记录 | 下载文件（同上） |
| `Qwen3.5-4B-Q8_0.gguf` | 4,482,403,488 | 4.175 GiB | 8.526 | ⚠️ 未记录 | 下载文件（同上） |

> ⚠️ **不可与 `ours-*` 混引**：`Qwen3.5-2B-Q4_K_M.gguf`（unsloth，5.445 BPW）与 `ours-2B-Q4_K_M.gguf`（自建，5.418 BPW）**不是同一文件**，字节数差 6,439,360 B、位宽差 0.51%（`results/量化产物台账.md` 文首对照表）。

---

## 5. 待回填清单（board-ops 汇报后补齐）

| # | 待补 | 落到哪 |
|---|---|---|
| 1 | `ours-4B-Q4_0` / `ours-4B-Q4_K_M`（可选 Q8_0）的字节数 + sha256 + 量化日志 | 本表 §3 + `models/gguf/summary.csv` |
| 2 | unsloth Q4_0 / Q8_0（2B/4B 共 4 档）的 sha256 | 本表 §4 |
| 3 | `ours-2B-*` / `ours-4B-*` 的性能（`bench.csv` 行，label 待 lead 定） | `results/bench.csv` + 对照表 |

> **2026-11-05 更新（状态，不改任何数字）**：
> - **#1 部分已可关闭**：`ours-4B-Q4_0` / `ours-4B-Q4_K_M` 的字节数 + sha256 已登记在 `results/对照表.md` §二（本文 §3 的更新注已指向它）；
>   仍缺的是**板上 `sha256sum` 原件复核**与**量化日志**（`models/gguf/summary.csv` 无 4B 行）。`ours-4B-Q8_0` 仍无记录。
> - **#3 已完成**：`results/bench.csv` 现有 `label ∈ {base-ours-km, opt-ours-q4_0}` 共 8 行（`bench.csv:16-23`），
>   label 已由 board-ops 定为这两个；对照结论见 `results/对照表.md` §一。
> - **#2 仍待补**（unsloth 四档 sha256 未记录），命令见 `results/产物台账_对账.md` §7 R4。

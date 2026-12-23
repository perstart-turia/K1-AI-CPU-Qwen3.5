# patches/ 目录说明

本目录记录源码层的插桩与机制实验，供复现 WP1 归因与 WP2b 机制 A/B，不是提交包性能结果的来源。报告两组对照与部署脚本用的都是厂商 apt 包 `llama.cpp-tools-spacemit 0.1.1-bpo1+6`（build `17ce6aa`），不用这些补丁。

## 上游基线与工具链

| 项 | 值 |
|---|---|
| 上游仓库 | `ggml-org/llama.cpp`（github.com） |
| commit | `f12aaa344c971556ec35be054d7aac1d901fd510`（"Fix failing RocM tests (#30611)"） |
| 工具链 | `spacemit-toolchain-linux-glibc-x86_64-v1.2.4`，`riscv64-unknown-linux-gnu-gcc 15.2.0` |
| 构建 | `-DGGML_CPU_RISCV64_SPACEMIT=ON` 等，完整 cmake 命令在 [build.md](build.md) §4 |
| 无补丁基线产物 | `build_orig_bin.tar.gz`（6,809,246 B），sha256 见 build.md §5 |

build.md 是这次交叉编译的完整记录（源码、工具链、cmake、板端 banner、ABI 核对、产物 sha256）。

## 补丁清单

| 文件 | 类别 | 作用 | 开关 | 状态 |
|---|---|---|---|---|
| `0000-profiling-instrumentation.patch` | 测量插桩 | 给 scheduler / graph compute 加耗时打点，只打印不改计算（3 文件） | `GGML_SPACEMIT_PROF=1` | WP1 归因专用，不交付 |
| `0001-redundant-activation-pack.patch` | 候选优化 | v1：跳过重复的 activation pack（`ime.cpp`） | `LLAMA_SPACEMIT_SCHED_OPT=1` | 有 bug，已被 0001a 取代，仅留档 |
| `0001a-fix-cache-key.patch` | 修复 | 把 0001 的缓存键从 `src1->data` 地址改为张量身份，v2 | `LLAMA_SPACEMIT_SCHED_OPT=1` | v2 未通过逐字节 A/B 检查，不纳入默认 |

三个补丁默认关闭：环境变量未设置时走与上游相同的分支。

## 应用顺序

`0000` 独立应用，用于单独的插桩构建（build_prof），不与其他补丁叠加。`0001` 后叠加 `0001a` 才是 v2，`0001a` 的 diff 基于已打 `0001` 的 `ime.cpp`：

```bash
git apply 0001-redundant-activation-pack.patch 0001a-fix-cache-key.patch
```

`0001` 单独使用是错误实现：缓存键用 `src1->data` 裸地址，graph allocator 会复用地址，导致漏 pack、logits 错误。

## 谁用了补丁

未用补丁：

- 报告两组对照（对照一 Q4_K_M+imatrix vs Q4_0、对照二 ub512 vs ub128）与 `scripts/deploy.sh` 部署都用厂商 apt 包。
- WP2b 的 A 基线用无补丁的 build_orig。

用了补丁：

- WP1 归因：build_prof（`0000`）。
- WP2b A/B：实验臂 build_opt2（`0001` + `0001a`，v2）；build_opt（`0001`，v1）是中间版本，未采用。

## 结果与边界

- `0000`：只测量，无性能收益。
- `0001`（v1）：漏 pack、logits 错误，被首 token 逐字节 A/B 抓出。
- `0001a`（v2）：修复地址键后仍未通过逐字节 A/B 检查（输出与无补丁基线不一致），且主指标仅 +1.1%，低于 3% 门槛；不纳入默认方案，交付二进制仍是无补丁的 build_orig。
- build.md §7 里 4B pp512 自编译 +22.8% 是跨 build 观测（自编译 f12aaa3 vs 厂商 build 17ce6aa，GCC 与 `-fa` 口径都不同），不是这些补丁的收益，不进任何收益表。

复现用完整命令见 build.md（§2 clone/checkout、§3 工具链、§4 cmake、§9 各构建目录）。

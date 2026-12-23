# WP2a — 用 SpacemiT 工具链交叉编译 IME1 版 llama.cpp（"原实现"基线）

状态：**构建成功 / 板端 sanity 已跑**（4B 行见 §7）。
用途：为 WP2b 的源码层机制改造提供**同源码、同工具链、未打补丁**的 A/B 基线二进制。
本文件只记录事实与原始证据路径；判断性的性能结论在 `results/`。

---

## 1. 结论摘要

| 项 | 结果 |
|---|---|
| 交叉编译 | 成功，rc=0 |
| IME 规格 | 编译期 `RISCV64_SPACEMIT_IME_SPEC: RISCV64_SPACEMIT_IME1;RISCV64_SPACEMIT_IME2`（两者都编入） |
| 板端运行时 | `use_ime1: 1, use_ime2: 0, perfer_core_arch_id: a03c, num_perfer_cores: 4` |
| TCM | `tcm is available, blk_size: 131072, blk_num: 4, is_fake_tcm: 0` |
| 2B Q4_0 pp512 / tg128 | **12.83 ± 0.91 / 3.55 ± 0.01 t/s**（厂商 13.02 / 3.576） |
| 4B Q4_0 pp512 / tg128 | 见 §7（厂商 5.138 / 1.709） |
| 与厂商基线差异 | 2B：pp −1.5%，tg −0.7%（在 ±20% 允许带内，且非量级差异） |

---

## 2. 源码

| 项 | 值 |
|---|---|
| 仓库 | `https://github.com/ggml-org/llama.cpp.git`（WSL 内 clone，`--filter=blob:none`，25 s） |
| commit | `f12aaa344c971556ec35be054d7aac1d901fd510`（`Fix failing RocM tests (#30611)`） |
| 与板端一致性 | 板端 `/root/k1llm/src` `git status --short` 为空、`git rev-parse HEAD` = 同一 commit，文件清单逐项相同（`ggml/src/ggml-cpu/spacemit/{ime,ime_env,ime1_kernels,...}.cpp` 15 个 + `cmake/riscv64-spacemit-linux-gnu-gcc.cmake`） |
| 备份 | 板端 `/tmp/llama-f12aaa3.tar.xz`（`git archive HEAD \| xz -6`，26,177,664 B，sha256 `8030d8fd…da46ef`），仅作兜底，实际未使用 |
| 版本号 | `llama-bench --version` → `version: 0.7.0-dev (build 11682, commit f12aaa344)`，`built with GNU 15.2.0 for Linux riscv64` |

工作目录（WSL ext4，非 /mnt/d，避免 drvfs 慢）：
- 源码：`~/llama.cpp`；构建：`~/llama.cpp/build-orig`
- 日志：`~/work/logs/{configure.log,build.log}`

## 3. 工具链

| 项 | 值 |
|---|---|
| 包 | `spacemit-toolchain-linux-glibc-x86_64-v1.2.4.tar.xz` |
| 下载源 | `https://archive.spacemit.com/toolchain/spacemit-toolchain-linux-glibc-x86_64-v1.2.4.tar.xz`（厂商 CDN）。GitHub release 原链接同文件，实测 ~480 KB/s，CDN ~7 MB/s，故改用 CDN；两者 `Content-Length` 均为 **453,196,620 B** |
| 字节数 | 453,196,620 |
| sha256 | `f93b4a16de8c7cd6a147cddcfb490678e88df35570e178b3164138be28fa06b6` |
| 解压位置 | `~/spacemit/spacemit-toolchain-linux-glibc-x86_64-v1.2.4`（ext4，3.0 GB） |
| 编译器 | `riscv64-unknown-linux-gnu-gcc (gf3b8c022145) 15.2.0` |
| sysroot glibc | 2.39 |
| `RISCV_ROOT_PATH` | 上述目录（`FindSMTIME.cmake` 依赖） |

注：GitHub API 在本机不可达（HTTP 000），无法取 release asset 的官方 digest；以 CDN/GitHub 相同的 `Content-Length` + 本地 sha256 作为可复现标识。

## 4. 构建

完整命令（与 `docs/build-riscv64-spacemit.md` 逐字一致，仅补 `-G "Unix Makefiles"`，因 WSL 无 ninja）：

```bash
export RISCV_ROOT_PATH=$HOME/spacemit/spacemit-toolchain-linux-glibc-x86_64-v1.2.4
cd ~/llama.cpp
cmake -B build-orig -G "Unix Makefiles" \
    -DCMAKE_BUILD_TYPE=Release \
    -DGGML_CPU_RISCV64_SPACEMIT=ON \
    -DGGML_CPU_REPACK=OFF \
    -DLLAMA_OPENSSL=OFF \
    -DGGML_RVV=ON \
    -DGGML_RV_ZVFH=ON \
    -DGGML_RV_ZFH=ON \
    -DGGML_RV_ZICBOP=ON \
    -DGGML_RV_ZIHINTPAUSE=ON \
    -DGGML_RV_ZBA=ON \
    -DCMAKE_TOOLCHAIN_FILE=$PWD/cmake/riscv64-spacemit-linux-gnu-gcc.cmake \
    -DCMAKE_INSTALL_PREFIX=build-orig/installed
cmake --build build-orig --parallel $(nproc) --config Release
```

脚本：`scripts/build_orig.sh`（可重跑）。耗时：configure 19.7 s，build ≈ 3 min 42 s（24 线程，全 target）。

关键 configure 输出（完整见 `~/work/logs/configure.log`）：

```
-- The C compiler identification is GNU 15.2.0
-- Performing Test SPACEMIT_RISCV_COMPILER_SUPPORT_IME1 - Success
-- Performing Test SPACEMIT_RISCV_COMPILER_SUPPORT_VMADOT_S4 - Success
-- Performing Test SPACEMIT_RISCV_COMPILER_SUPPORT_VMADOT_S8 - Success
-- Performing Test SPACEMIT_RISCV_COMPILER_SUPPORT_VPACK - Success
-- Performing Test SPACEMIT_RISCV_COMPILER_SUPPORT_VNPACK - Success
RISCV64_SPACEMIT_IME_SPEC: RISCV64_SPACEMIT_IME1;RISCV64_SPACEMIT_IME2
-- Adding CPU backend variant ggml-cpu: -march=rv64gcv_zfh_zvfh_zicbop_zihintpause_zba_xsmtvdotii;-mabi=lp64d
```

> 说明：K1（X60）运行时只会走 IME1 路径（`use_ime1=1, use_ime2=0`），IME2 代码被编入但不执行；这也是厂商文档预期的组合。

构建日志尾部（`~/work/logs/build.log`，174,647 B）：

```
[ 99%] Linking CXX executable ../../bin/llama-cli
[ 99%] Built target llama-cli
[100%] Linking CXX executable ../bin/llama
[100%] Built target llama-app
[100%] Linking CXX executable ../bin/test-chat
[100%] Built target test-chat
== build rc=0
```

## 5. 产物与部署

打包：`scripts/pack_binaries.sh` → `build_orig_bin.tar.gz`，**6,809,246 B**，
sha256 `f5c529d1f7fb3046df480dcf397da5e7b142581054756d9182a112c9110a83b2`
（6 个可执行 + 全部 `lib*.so*`，符号链接保留）。

板端位置：`/root/k1llm/opt/build_orig/`（新建目录，未覆盖厂商 `/usr/bin`、未动 apt 包）。

| 文件 | sha256（前 16 位） |
|---|---|
| llama-bench | `a7f16661b1543c0a` |
| llama-completion | `08c268ae0d35a791` |
| llama-server | `a1b362001e4ea74e` |
| llama-quantize | `a26ca775c1058822` |
| libggml-cpu.so.0.27.0 | `9d8b6e3d964cb740` |
| libllama.so.0.7.0 | `34bd121d501eee0a` |
| libllama-common.so.0.7.0 | `4f210bb4b32dc772` |

完整清单：`bin_sha256.txt`（随包，实测与板端 `sha256sum` 一致）。

运行时：二进制 RPATH 指向构建机路径（`构建机的 ~/llama.cpp/build-orig/bin`），板端不存在，因此**必须** `export LD_LIBRARY_PATH=/root/k1llm/opt/build_orig`。

ABI 核对（`scripts/check_abi.sh`，交叉产物要求 vs 板端运行时）：

| 需求 | 产物要求 | 板端提供 | 结论 |
|---|---|---|---|
| GLIBC | 2.38 | 2.39 | OK |
| GLIBCXX | 3.4.32 | 3.4.33 | OK |
| CXXABI | 1.3.15 | 1.3.15 | OK |
| libgcc | GCC_3.4 | GCC_14.0.0 | OK |

（板端 `ldd` = `Ubuntu GLIBC 2.39-0ubuntu8bb1`，`libatomic.so.1` 存在。）

## 6. 运行时 banner（板上实测）

```
CPU_RISCV64_SPACEMIT: tcm is available, blk_size: 131072, blk_num: 4, is_fake_tcm: 0
CPU_RISCV64_SPACEMIT: num_cores: 8, num_perfer_cores: 4, perfer_core_arch_id: a03c, exclude_main_thread: 0, use_ime1: 1, use_ime2: 0, mem_backend: HPAGE, cpu_mask: f, aicpu_id_offset: 0
CPU_RISCV64_SPACEMIT: alloc_chunk: open(/dev/tcm_sync_mem) failed, errno=2
CPU_RISCV64_SPACEMIT: failed to allocate init_barrier from shared mem, falling back to heap
```

- `use_ime1: 1` 满足验收要求。
- `/dev/tcm_sync_mem` 不存在 → `init_barrier` 退回 heap。这是板端内核/设备节点现状，**不是**本构建引入；`/dev/tcm` 存在且 TCM 可用。
- `mem_backend: HPAGE`。

## 7. 板端 sanity（自编译 vs 厂商包）

条件：Q4_0，`-t 4 -fa off -b 2048 -ub 128 -p 512 -n 128 -r 3`，memcap **7G**，持 `/root/k1llm/.board.lock` 串行执行，cgroup 跑完自动消失（`ls -d /sys/fs/cgroup/k1bench` = absent）。

| 模型 | 指标 | 自编译 f12aaa3 | 厂商包基线 | 差异 |
|---|---|---|---|---|
| 2B Q4_0 | pp512 t/s | 12.83 ± 0.91 | 13.02 | −1.5% |
| 2B Q4_0 | tg128 t/s | 3.55 ± 0.01 | 3.576 | −0.7% |
| 2B Q4_0 | cgroup peak | 869 MiB | — | — |
| 2B Q4_0 | oom_kill / rc | 0 / 0 | 0 / 0 | — |
| 4B Q4_0 | pp512 t/s | 6.31 ± 0.01 | 5.138 | +22.8% |
| 4B Q4_0 | tg128 t/s | 1.71 ± 0.00 | 1.709 | +0.06% |
| 4B Q4_0 | cgroup peak | 2103 MiB | — | — |
| 4B Q4_0 | oom_kill / rc | 0 / 0 | 0 / 0 | — |

判定：2B 与厂商基线同量级且差异 <2%，**不是**"低一个量级"，说明 IME1 确实启用（否则 pp 会掉到 1–2 t/s 量级）。

> **合规提示（4B +22.8% 的正确读法）**：这是**跨 build 观测**，不是本项目的优化收益。厂商包 build `17ce6aa`（旧 HEAD、GCC 14.3、`-fa 1` 的历史参数组合）与本基线 `f12aaa3`（GCC 15.2、`-fa off`）不同源。该数字**不得进入任何优化收益表、不得与其它数字相减**（见 `docs/` 的测量口径 §2.4.1 三条件）。它的唯一用途是说明"上游 HEAD/构建链差异带来的量级 > 单个源码补丁的预期尺度"，因此 WP2b 的 A/B **必须严格同 build**。此外 4B 的 pp512 只测到 `-p 512`，与厂商表的历史口径（pp128）也不是同一测试点，进一步限制可比性。

原始日志：板端 `/root/k1llm/opt/build_orig/logs/sanity_20261106_175047/`
（`bench_*.md`、`bench_*.err`、`peak_*.env`、`rc.txt`；`sanity_run.log` 为驱动日志）。本地副本见 `results/wp1_raw/sanity/`。

## 8. 备注与限制

1. `-fa` 在本 HEAD 是 `<on|off|auto>` 枚举，**不接受** `-fa 0`；sanity 用 `-fa off`，与厂商基线的 "fa off" 语义一致，但参数拼写与历史脚本里的 `-fa 0` 不同，跨版本比较时需注意。
2. 本 HEAD 的 `llama-bench` 没有 `-c` 参数（上下文由测试自行决定），因此 sanity 只做吞吐对照；固定上下文的实验在 WP1 用 `llama-completion -c 4096` 做。
3. cgroup peak 口径：`llama-bench` 在 cgroup **内**加载模型，peak 含模型页；`deploy.sh` 口径（WP0：2B 1036 MiB / 4B 2539 MiB）在 cgroup 外先做 sha256/mmap，两者**不可相减**。
4. 该二进制是 WP2b A/B 的"原实现"基线：同一 build、未打补丁、默认路径。

---

## 9. 三个构建目录（供 WP2b / WP3 / 复现引用）

三个目录都是同一 commit `f12aaa344`、同一工具链、同一 cmake 参数，区别只在**源码是否有插桩/补丁**。

| 目录（板端） | 源码工作树（WSL） | 内容 | 用途 |
|---|---|---|---|
| `/root/k1llm/opt/build_orig/` | `~/llama.cpp`（pristine） | 未打补丁、无插桩 | **A/B 的 A 基线 / control**、WP1 生产矩阵 |
| `/root/k1llm/opt/build_prof/` | `~/llama-prof` | `patches/0000-profiling-instrumentation.patch`（+64 行，3 文件） | **仅测量**，env `GGML_SPACEMIT_PROF=1`；**绝不提交** |
| `/root/k1llm/opt/build_opt/` | `~/llama-opt`（v1） | `patches/0001-redundant-activation-pack.patch`（+55 行） | **v1，已被 v2 取代**（地址 aliasing bug），仅留档 |
| `/root/k1llm/opt/build_opt2/` | `~/llama-opt`（v1+0001a） | `+ patches/0001a-fix-cache-key.patch` | WP2b 正式 A/B（张量身份键）；**判定不纳入默认** |

二进制 sha256（板端实测，与本地一致）：

| 文件 | build_orig | build_opt (v1) | build_opt2 (v2, 正式 A/B) |
|---|---|---|---|
| `llama-completion` | `08c268ae0d35a7916b6f236ca0183b1b27bb2b8385a5bf48788b5c9a4143c58c` | `daf387845badb7b1bbd313c443350debeae77695c7fe492c7616e71714a608ee` | `22e308291648b3db0c290d4911937f35f5e990118576c412d7b81d8e27fbbdd7` |
| `llama-bench` | `a7f16661b1543c0aae1019fdd9ef32255674832e0c2d445866e859c2ae0ac08f` | `54280ca4bb802dd2aeaa7dc8292815b07e0842a583324cfed0673dd68beb081c` | 见 `/root/k1llm/opt/build_opt2/` 内文件 |
| `libggml-cpu.so.0.27.0` | `9d8b6e3d964cb740b9fb8eac81c0e6ee008c745858833cc5209eb94e2048a0dd` | `083528652bb83796ac51f646ad11909d95063cf6621217ea4348276816e9cc92` | 见 `/root/k1llm/opt/build_opt2/` 内文件 |

**WP2b 开关**：`LLAMA_SPACEMIT_SCHED_OPT`
- 默认值：**未设置 = 关闭**；只有 `1`（或以非 `0` 开头）才启用新路径。
- 关闭时 `ime.cpp` 走与上游逐字相同的分支（只多一次静态缓存的环境变量查询 + 一次四元组比较，不改变任何写入）。
  **已用 control 验证**：未打补丁的 `build_orig` 与"打过补丁但 env 关"的输出逐字一致（见 `results/wp2_ab.md` §4）。
- 不支持的形状/条件自动回到原路径（键不匹配即不跳过）。
- **判定：不纳入默认方案**（正确性未通过 + 主指标 +1.1% < 3%）。交付二进制仍是 `build_orig`。

垃圾回收：`build_prof` 仅 WP1 使用，`build_opt`（v1）仅留档，两者都不参与交付；`build_orig` / `build_opt2` 保留供复现。

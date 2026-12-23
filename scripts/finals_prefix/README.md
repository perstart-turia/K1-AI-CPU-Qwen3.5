# 选拔赛实验运行说明

先准备好 K1 板端环境和对应规格的 Q4_0 GGUF。实验用厂商 llama.cpp（build `17ce6aa`）、Python 3、curl、用户级 systemd 和 cgroup v2。脚本会直接读取传入的 GGUF，不会下载或转换模型。

默认使用 `/usr/bin/llama-server`。如果运行时装在其他目录，用 `K1_RUNTIME_BIN` 指定二进制目录，有额外的动态库目录时用 `K1_RUNTIME_LIB` 指定。脚本将内存限制在 7 GiB，禁用 swap。运行前确认板端回环端口 18080 空闲。

从完整工程根目录运行：

```bash
bash scripts/finals_prefix/run.sh 4B layout models/gguf/ours-4B-Q4_0.gguf
bash scripts/finals_prefix/run.sh 4B mixed models/gguf/ours-4B-Q4_0.gguf
```

| 实验参数 | 支持的模型 | 含义 |
|---|---|---|
| `1k` | 2B、4B | 约 1.1k token 的配对实验 |
| `3.5k` | 4B | 约 3.6k token 的配对实验 |
| `manual` | 4B | 合成文本中的编号检索 |
| `update` / `update-cp128` | 4B | 修改位置对照，分别用默认及 128-token 检查点参数 |
| `layout` | 4B | 两种字段顺序对照 |
| `mixed` | 4B | 固定布局下的两套复用开关对照 |

每轮写入 `results/finals_prefix/runs/` 下独立目录，可用 `K1_RESULTS_DIR` 指定输出位置。结果包括固定输入、逐请求 JSONL、服务端日志和 cgroup 数据。2B 短档原实验中一个问题两侧均答错，脚本会跑完整轮并保留非零退出码。先查看逐组的计量有效性、正确性和输出一致性，再解释结果。4B 混合序列已有一轮板端实测约 30 分钟，其他组耗时随请求数和输入长度变化。

# K1 Edge Inference Scheduling Gateway (`gateway/`)

面向 **SpacemiT K1（8 GB 内存）+ Qwen3.5 混合架构（Gated DeltaNet + Full Attention）** 的零外部依赖边缘推理调度网关，兼容 OpenAI `/v1/chat/completions` 接口并内置实时遥测可视化演示界面。

## 核心模块与论文依据

| 模块 | 文件 | 核心机制 | 理论来源 |
|---|---|---|---|
| **多槽前缀亲和路由器** | `radix_router.py` | 基于最长公共前缀（LCP）与 LRU 淘汰将多份文档固定映射至 `llama-server` 的 `-np K` 独立槽位，避免混合循环架构开启 `--cache-ram` 挂起或单槽驱逐失忆 | SGLang / RadixAttention (Zheng et al., NeurIPS 2024) |
| **提示词结构化重排与压缩** | `prompt_optimizer.py` | ① 自动按「系统指令 → 静态文档 → 可变状态 → 当前问题」重排；② 冷启动长文档实体保真压缩；③ 超 8k 拐点多轮历史滚动压缩 | Prompt Cache (MLSys 2024)、LLMLingua-2 (ACL 2024)、StreamingLLM (ICLR 2024) |
| **网关服务与防截断续写** | `server.py` | 透明代理 `llama-server`，注入 `id_slot` 与 `cache_prompt`，支持 `finish_reason=length` 自动续写，暴露 `/k1/stats` 实时内存/命中率遥测 | 结合 K1 `7 GiB cgroup` 与厂商 `--spec-type ngram-*` 零内存投机解码 |
| **交互对比演示页** | `demo_ui.html` | 本地浏览器直连网关 `/` 即可演示多手册切换命中、代码改写 N-gram 提速与实时 7 GiB 内存水位 | 零构建、纯原生 HTML/JS |

## 快速启动（K1 板端）

1. 在 7 GiB cgroup 内启动双槽 + N-gram 投机解码的厂商 `llama-server`：

```bash
systemd-run --user --wait --pipe -p MemoryMax=7G -p MemorySwapMax=0 \
  /usr/bin/llama-server -m models/gguf/ours-4B-Q4_0.gguf \
  --host 127.0.0.1 --port 18080 -c 16384 -t 4 -tb 4 -b 2048 -ub 128 -np 2 \
  -fa off -ctk f16 -ctv f16 --cache-ram 0 \
  --spec-type ngram-simple --spec-ngram-simple-size-n 6 --spec-ngram-simple-size-m 16 --spec-ngram-simple-min-hits 1
```

2. 启动调度网关（默认监听 `8090`）：

```bash
python3 -m gateway.server --host 0.0.0.0 --port 8090 --backend http://127.0.0.1:18080 --slots 2 --auto-continue 1
```

3. 浏览器打开 `http://<k1-ip>:8090/` 即可查看实时演示面板，或通过 `/v1/chat/completions` 调用。

## 离线单元测试

```bash
python3 -m unittest -v gateway.test_gateway
```

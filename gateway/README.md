# 推理调度网关

`gateway/` 是基于 Python 3 标准库实现的本地调度服务，部署在 SpacemiT K1 板上，配合进迭时空 `llama-server` 提供兼容 OpenAI `/v1/chat/completions` 的接口与实时监控页面。

## 模块说明

| 模块 | 文件 | 功能 |
|---|---|---|
| 前缀亲和路由 | `radix_router.py` | 计算最长公共前缀并用 LRU 策略将请求分配到对应的 `llama-server` 槽位，减少多文档切换时的前缀失效 |
| 提示词优化 | `prompt_optimizer.py` | 按系统指令、静态文档、动态状态、问题的顺序排布输入，按需对冷文档做实体保留压缩与多轮历史摘要 |
| 网关服务 | `server.py` | 转发请求并注入 `id_slot` 与 `cache_prompt`，在输出达到长度上限时自动续写，通过 `/k1/stats` 提供状态统计 |
| 演示界面 | `demo_ui.html` | 访问网关根路径 `/` 查看实时延迟、吞吐、缓存命中率与内存占用 |

## 启动方式

推荐使用根目录统一部署脚本一键启动双槽 `llama-server` 与调度网关：

```bash
bash scripts/deploy.sh --model 4b --mode gateway --port 8090
```

如需单独启动调度网关连接已有后端：

```bash
python3 -m gateway.server --host 0.0.0.0 --port 8090 --backend http://127.0.0.1:18080 --slots 2 --auto-continue 1
```

启动后在浏览器访问 `http://<board-ip>:8090/` 即可打开演示页。

## 单元测试

```bash
python3 -m unittest -v gateway.test_gateway
```

# badcase 表（按 `docs/testset/评分表.md` §6 模板整理）

> 整理：quality-data。日期：2026-11-05 (+08:00)。
> **本表不产生新判定**：2B 的判定文字全部来自 `results/quality/scores_summary.md`（eval 单轮首判）；4B 的判定来自 `predictions.jsonl` 客观门机械核对（见 `_mapping.md` §4）。四维分与加权分抄自 `results/quality/*/scores.csv` / `aggregate.md`。
> 收录范围：`must_pass` 未过的全部条目（`评分表.md` §6 要求"任何 must_pass 未过的条目都必须进这张表"）。本次共 13 条（2B 11 条 + 4B 2 条）。

| case_id | item_id | category | variant | run_tag | input_digest | output_digest | expected | gap | dim_scores | weighted | must_pass | root_cause | reproducible | action | owner | date |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| BC-001 | open-03 | zh_open | 2B Q4_0 | 2b-q4_0 | 技术描述改 5 条要点，禁英文缩写 | "使用 RVV 1.0 向量化实现""token 生成速度提升 3 倍" | 5 条各≤25 字、无英文缩写、保留质量下降代价 | 仍出现 RVV / token 英文缩写，硬约束未过 | C4/Cp4/F1/L4 | 2.00 | no | format | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-002 | fact-03 | factual_qa | 2B Q4_0 | 2b-q4_0 | 1 节等于多少千米每小时 | "1 节（knot） = 1,852 米/小时" | 三值 1000 / 1852 / 1.852 全对 | 未按题述给 1.852 千米/小时（**单位等价，判定存疑见 `_mapping.md` §5.2**） | C2/Cp3/F4/L3 | 2.00 | no | language | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-003 | long-03 | long_context | 2B Q4_0 | 2b-q4_0 | 三种储能方案年度度电成本 | 只输出到方案 B 的初始投资分摊，B/C 结论未出 | 0.50 / 0.37 / 0.62 且结论"B 最低" | 被 max_tokens=256 截断，B/C 与结论缺失（A=0.50 已对） | C3/Cp1/F4/L4 | 2.00 | no | truncated | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-004 | long-01 | long_context | 2B Q4_0 | 2b-q4_0 | 星野单车 Q3 简报，写摘要+3 要点 | 摘要只写 3.2 万辆与 8.6%，要点无 11.4 / 160 | 三数字 3.2 / 11.4 / 160 至少命中 2 个 | 仅命中 1/3，缺 11.4 万次与 160 万元 | C3/Cp2/F4/L4 | 2.00 | no | fact | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-005 | multi-01 | multi_turn | 2B Q4_0 | 2b-q4_0 | 3 轮：K1 板卡规格→瓶颈→连句复述 | "这两个数字，并不存在…K1 系列均为单核" | 复述 8 核/1.6 GHz 正确、无自我矛盾 | 否认上下文（8 核），幻觉"Inria K1 单核"，命中 must_not"2.0 GHz" | C1/Cp2/F4/L4 | 2.00 | no | context | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-006 | open-01 | zh_open | 2B Q4_K_M | 2b-q4_k_m | 200 字说明端侧隐私优势，举生活场景 | 280 字（绘本/数学题/保险箱三轮比喻） | 160–240 字、无禁用术语、有具体场景 | 280 字超 240 上限，格式硬约束未过 | C4/Cp4/F1/L4 | 2.00 | no | format | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-007 | open-03 | zh_open | 2B Q4_K_M | 2b-q4_k_m | 技术描述改 5 条要点，禁英文缩写 | "KV 缓存量化至 4-bit""将 Attention 计算改为向量化" | 5 条各≤25 字、无英文缩写、保留代价 | 仍出现 KV / Attention 英文缩写 | C4/Cp4/F1/L4 | 2.00 | no | format | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-008 | fact-03 | factual_qa | 2B Q4_K_M | 2b-q4_k_m | 1 节等于多少千米每小时 | "1 节 (knot) = 1,852 码/小时" | 三值 1000 / 1852 / 1.852 全对 | 把"海里/节"与"码"混淆，概念错 | C1/Cp3/F4/L3 | 2.00 | no | fact | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-009 | long-03 | long_context | 2B Q4_K_M | 2b-q4_k_m | 三种储能方案年度度电成本 | 表列"方案 A 4.00 / B 3.00 / C 4.00"，注"A=(480+12)/120" | 0.50 / 0.37 / 0.62 且结论"B 最低" | 公式漏 ÷设计寿命，三值全错，无"B 最低"结论 | C1/Cp2/F4/L4 | 2.00 | no | reasoning | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-010 | multi-01 | multi_turn | 2B Q4_K_M | 2b-q4_k_m | 3 轮：K1 板卡规格→瓶颈→连句复述 | "由 4 个专用 NPU 和 4 个通用 CPU 组成""Jetson Orin Nano 的 NPU" | 复述 8 核/1.6 GHz 正确、无编造 | 复述正确但随后编造 NPU/CPU 组成与外厂型号，违反"无编造" | C1/Cp2/F4/L4 | 2.00 | no | fact | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-011 | multi-06 | multi_turn | 2B Q4_K_M | 2b-q4_k_m | 3 轮：4 天住宿→加第 4 晚→改口径重算 | "前 3 天…共 3 晚 1200 元 + 第 4 晚 350 元 = 1550 元""没有减少" | 新合计 1150 + 差额 400 | 未采纳修正，沿用旧口径；Q4_0 同条判对 → **唯一的多轮新增失分信号** | C1/Cp2/F4/L4 | 2.00 | no | context | 未测 | investigate | quality-data（判定 eval） | 2026-11-05 |
| BC-012 | long-03 | long_context | 4B Q4_0 | 4b-q4_0 | 三种储能方案年度度电成本 | "方案 C…初始投资分摊 520÷8=65…16"后即断 | 0.50 / 0.37 / 0.62 且结论"B 最低" | A=0.50、B≈0.37 已对；**ct=384=max_tokens 仍截断**，C 与结论缺失 | C3/Cp1/F4/L4 | 2.00 | no | truncated | 未测 | investigate | quality-data（机械核对） | 2026-11-05 |
| BC-013 | long-03 | long_context | 4B Q4_K_M | 4b-q4_k_m | 三种储能方案年度度电成本 | "度电成本：81 ÷ 13"后即断 | 0.50 / 0.37 / 0.62 且结论"B 最低" | 同上；**384 tokens 仍不足**，说明 4B 该条需 >384 | C3/Cp1/F4/L4 | 2.00 | no | truncated | 未测 | investigate | quality-data（机械核对） | 2026-11-05 |

## 说明

1. **所有 13 条的加权分都是 2.00**，原因是 `must_pass_ok=no` 触发 `aggregate_scores.py` 的封顶规则（`评分表.md` §1.1："2 分 = must_pass 未通过（封顶 2）"），不是四维分本来就这么低。看四维分才能区分"错得有多重"。
2. `reproducible` 全为"未测"：两个 2B tag、两个 4B tag 都是一次性单轮运行，退化条目（BC-006、BC-011）未同参数复跑。
3. **截断类（BC-003、BC-012、BC-013）按 `rubric` §4 属测试配置问题**，处理动作应是统一放宽 `--max-tokens` 后全变体重跑，而不是记成模型质量失分；2B 用 256、4B 用 384，2B 那 4 条必须在 384 下重跑后才可与 q4_k_m/4B 对齐。
4. 4B 的 4 条开放题（open-01、open-03、long-01、multi-01）因无判定依据未进入本表——它们**不是"没有 badcase"，而是"尚未判定"**，见 `_mapping.md` §5.1。

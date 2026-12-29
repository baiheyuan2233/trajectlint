# 生态增量调研与非侵入式接入方案

> **状态声明**：本文档为 **公开仓库调研与本地非侵入式接入准备方案**（2026-12-30 实查）。**当前尚无可核实的第三方独立维护项目采用记录**；未经维护者同意，不外发日志、不提交 PR、不发送消息。

---

## 1. 公开 MoonBit Agent / Trace 候选项目对比（实查元数据）

数据来源：2026-12-30 通过 `moon search` 与 `gh repo view` 只读查询公开仓库。

| 候选包 (`mooncakes`) | 仓库 | 许可 | 下载量（当日） | 最近推送 | 核心职责 | 与 `trajectlint` 的结合点 |
| :--- | :--- | :---: | ---: | :---: | :--- | :--- |
| **`guo-dong-123/moon-trace@0.1.3`** | [moon-trace](https://github.com/guo-dong-123/moon-trace) | MIT | 104 | `2026-10-29` | Agent 执行 span 跟踪、JSON 持久化、TUI/HTML 可视化与回放 | **首选接入对象**：原生 `Trace`/`Span` JSON 导出，自带 `examples/` 无密钥演示与 `replay_agent` / `failure_diagnosis` |
| `moonbitstack/mooneval@0.2.2` | [mooneval](https://github.com/moonbitstack/mooneval) | Apache-2.0 | 注册表可用 | `2026-12-29` | 离线/CI 评测、步骤匹配、RAG/轨迹评分器 | 已在 `integration/consumer` 完成三库联合消费验证（非外部维护者采用） |
| `btlqql/moon_tracelens@0.4.1` | [moon-tracelens](https://github.com/btlqql/moon-tracelens) | Apache-2.0 | 85 | `2026-10-21` | 字节帧日志采集、事件规范化、查询与请求关联 | 偏底层日志分桶与恢复，缺少显式回答-调用引用字段 |
| `moonbitstack/moonacp@0.3.2` | [moonacp](https://github.com/moonbitstack/moonacp) | Apache-2.0 | 1,136 | `2026-12-26` | Agent Client Protocol 传输与可选 OTel 跟踪 | 传输层协议，可作为后续采集端来源，不直接产出评测数据集 |
| `weopqrst/agent@0.5.1` | [mihujiang/MoonBit](https://github.com/mihujiang/MoonBit) | Apache-2.0 | 178 | `2026-08-24` | 类 LangChain Agent 框架与 ReAct 循环 | 可作为未来钩子接入点，当前暂无稳定 JSONL 轨迹导出契约 |

---

## 2. 首选适配对象：`guo-dong-123/moon-trace`（MIT）只读字段映射

实查 `src/trace/span.mbt` 公开结构：`SpanStatus`（`Running` / `Ok` / `Error` / `Skipped`）、`SpanEvent`（`timestamp_ms`, `name`, `data?`）、`Span`（`id`, `parent_id?`, `trace_id`, `name`, `start_time_ms`, `end_time_ms?`, `duration_ms?`, `input?`, `output?`, `status`, `error_message?`, `metadata`, `events`）、`Trace`（`id`, `root_span_id?`, `start_time_ms`, `end_time_ms?`, `spans`）。

| `moon-trace` 字段 | 映射至 `trajectlint` 字段 | 诚实的语义差距与处理策略 |
| :--- | :--- | :--- |
| `Trace.id` | `Trajectory.id` | 直接映射（报告中仍匿名化为 `traj#<hex>`） |
| `Span.id` | `ToolCall.call_id` | 直接映射；若出现重复 ID 将触发 `R02-DUP-CALL-ID` 与 `AmbiguousDuplicateCallId` |
| `Span.name` | `ToolCall.tool_name` | 直接映射；`metadata["url"]` 若存在则映射到 `ToolCall.url` |
| `Span.start_time_ms` / `end_time_ms` | `started_at` / `finished_at` | 毫秒转 RFC 3339 UTC；`end_time_ms` 为 `None` 或 `Running` 时不得伪造时间戳，保留缺失并在严格模式下如实 `HOLD` |
| `Span.status` (`Ok` / `Error` / `Skipped` / `Running`) | `CallStatus` | `Ok -> Success`，`Error -> Failed`（`error_message` -> `error_snippet`），`Skipped/Running -> Partial` |
| `Span.output` | `ToolCall.content` | 直接映射并计算真实 UTF-8 `reported_bytes` |
| `Turn.citations` / `delivered_at` / `retry_of` | *(原生缺失)* | **如实标注为缺失**，不得从 `parent_id` 臆造回答级引用；在兼容模式下报告 `turns_missing_citations`，严格模式下按合同 `HOLD` |

---

## 3. 冻结本地实测协议（待维护者授权后执行）

1. **前置条件**：获得目标仓库维护者明确同意与许可范围；所有真实日志**仅在本机离线处理**，绝不上传或外发原始内容。
2. **抽样窗口与冻结规则**：在运行 `trajectlint` 前先冻结连续 **30–50 条**真实轨迹（不足则按实报总数）、标注标准与排除规则；**不得事后修改样本集**。
3. **必报指标（严格区分真实异常与注入对照）**：
   - 总轨迹数 / 可审计数 / 因缺字段不可验证数（`turns_missing_citations`、`unverifiable_citations`）
   - 经维护者人工确认的真实问题数（**若为 0 则如实报 0**）
   - 误报数与保守拦截说明
   - 修复后复测结果与耗时
   - 人工注入对照用例**必须单独列表**，绝不混入真实异常统计
4. **交付物**：最小离线适配器（零侵入对方主仓）、脱敏统计表、可复跑命令、以及维护者真实反馈（Issue/PR 链接，若产生）。

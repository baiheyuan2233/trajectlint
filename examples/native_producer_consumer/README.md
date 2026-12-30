# Native MoonBit Producer + Consumer Example (`trajectlint`)

> **自建消费示例声明**：本目录为仓库维护者自建的独立 MoonBit 消费验证工程，仅调用已打包归档 `baiheyuan2233/trajectlint` 的公开严格发布 API（无 `_build/` 或私有路径引用）。**独立第三方维护者采用数仍为 `0`**。

本示例演示一个真实时间序工具调用 **Producer** 与 **TrajectLint** **Consumer** 的端到端闭环：

1. **Producer** 以单调递增事件时间戳生成 **10** 条受控场景（每条场景的预期结果均由 Producer 自身的事件时间与显式错误表独立推导，而非从 TrajectLint 输出反推；未匹配/孤立引用目标、重复 ID 和失败支持调用**绝不**落入默认 `GO`）：
   - `clean_chain`：工具调用在回答之前完成并交付 -> `GO`
   - `late_delivery_after_answer`：调用本身已完成，但异步交付时间戳晚于助手回答 -> `HOLD`（`R08-FUTURE-EVIDENCE`）
   - `async_delivered_before_answer`：异步工具调用在助手回答之前完成交付 -> `GO`
   - `failed_with_ordered_retry`：首次调用失败，后续通过显式 `retry_of` 在同一目标 URL 成功恢复并被引用 -> `GO`
   - `parallel_group_clean`：同一 `parallel_group` 内并行调用均在回答前交付 -> `GO`
   - `missing_citation`：严格模式下助手回答缺少引用 -> `HOLD`（`R08-UNVERIFIABLE-EVIDENCE`）
   - `orphan_citation`：引用不存在的 `call_id` -> `HOLD`（`R08-ORPHAN-ANSWER-REF`）
   - `dup_call_id`：轨迹内重复 `call_id` -> `HOLD`（`R02-DUP-CALL-ID`）
   - `failed_supporting_call`：支持性引用指向失败调用且无重试恢复 -> `HOLD`（`R08-FAILED-EVIDENCE`）
   - `unmatched_target`：工具列表为空但引用非空目标 -> `HOLD`（`R08-ORPHAN-ANSWER-REF`）
2. **Consumer** 分别调用三种纯 MoonBit 严格发布入口验证全部 **10** 条场景：
   - `audit_publishable_jsonl`（全量 JSONL）
   - `ProvenanceStreamSession::new_publishable`（B1 单遍流式）
   - `B2TwoPassSession::new_publishable`（B2 快照绑定两遍流式）

## 从独立发布归档复现

```sh
node scripts/verify_native_producer_consumer.mjs
```

该脚本会在仓库外的临时目录解压 `_build/publish/baiheyuan2233-trajectlint-0.2.0.zip`，创建隔离的 `moon.work`（因 `moon 0.1.20261218` 本地路径依赖需要工作区清单），在 **`js` 与 `wasm-gc`** 双后端编译并运行本示例，核对 6 条场景 × 3 种严格发布 API 的全部预期结果。

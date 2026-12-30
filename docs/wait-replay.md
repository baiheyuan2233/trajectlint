# 回放一批回答：最多等多久？

在已记录的轨迹中，如果让助手等到它所引用的结果全部交付，能减少多少迟交？比较时应保留哪些风险？这是事后分析，依赖已经观测到的到达时刻。线上系统无法提前知道回调何时发生。

## 从页面开始

下载包含本功能的 [Actions 构建](https://github.com/baiheyuan2233/trajectlint/actions) 中的 `trajectlint-replay`，解压后打开 TrajectLint.html，点击「等待模拟」。切换「当前订单」「试试 6 条混合样本」，选择不同预算查看变化。也可导入自己的 TrajectLint JSONL。没有引用关系及交付时间的纯聊天文本无法回答这个问题。

六条合成记录中，一次按时交付，其余五次分别晚 45、350、1200、4200 和 300 毫秒。最后一条另有邮箱。结果可通过下载混合样本后使用命令行复验。

| 单次上限 | 推迟的回答 | 仍迟交的引用 | 等齐成本上界 | 计入超时的模型总成本 | 审计 |
|---|---:|---:|---:|---:|---|
| 原始 | 0 | 5 | 0 ms | 0 ms | HOLD |
| 100 ms | 1 | 4 | 45 ms | 445 ms | HOLD |
| 500 ms | 3 | 2 | 695 ms | 1695 ms | HOLD |
| 2 s | 4 | 1 | 1895 ms | 3895 ms | HOLD |
| 10 s | 5 | 0 | 6095 ms | 6095 ms | HOLD |
| 60 s | 5 | 0 | 6095 ms | 6095 ms | HOLD |

从 2 秒提高到 10 秒，仅再解决一个迟交问题，需要为该回答等待 4.2 秒。提高到 60 秒没有额外收益。邮箱仍会阻止发布。是否值得等待取决于产品自己的响应时间要求。这组数字只描述演示样本。

## 从命令行复验

在解压目录用 Node 22 或 24 运行。下列两条命令分别返回 1、0，单独执行即可。

```sh
node wait.mjs samples/01-late.jsonl
node wait.mjs samples/02-on-time.jsonl
```

命令直接使用离线 HTML 内的 MoonBit WasmGC 模块。返回码由原始审计决定，模拟结果不会放行输入。输入或执行失败返回 2。没有写出修改后轨迹的入口。原始审计请看 policies[0]，其余五项是模拟。wait_upper_ms 为十进制字符串。JSON 中只包含相对时间、计数、固定分类及数字坐标。仍应按内部诊断数据保管。

## 模型与边界

1. **双语义明确区分**：
   - **`replay_wait_partial_jsonl`（推荐，`"wait_semantics": "partial_delivery"`）**：与 `compare_policies_jsonl` 共享同一时间推进与严格重审核心（`shift_batch_partial_delivery`）。在每个预算上限下将可回放回答推进至 `min(最晚交付时刻, 回答+预算)` 并严格早于 `next_turn`；先到达的引用会被挽回，超预算引用仍标记迟交（例如 +200ms / +2000ms 在 500ms 下为 1 条迟交、100/500/2000ms 对应 2/1/0）。离线网页「等待模拟」面板默认使用此入口。
   - **`replay_wait_jsonl`（旧兼容入口，`"wait_semantics": "legacy_all_or_nothing"`）**：保留原有“全有或全无”契约（仅当全部声明引用都在预算内才推迟回答，否则保持不动；500ms 下仍为 2 条迟交），用于兼容历史 `verify_wait.mjs` 回归，不与 `partial_delivery` 混用。
2. 入口使用严格发布解析器，拒绝不合法输入。原始行顺序保留。整批最多 2 MiB、1000 条非空记录、每行 256 KiB。网页在本地文件模式使用独立 Worker。更大数据请用原有 CLI 流式审计，不支持该模拟。
3. 建立调用索引和全局重复 ID 集合。只模拟所有直接支持引用可定位、状态成功、正文有效、交付时间有效且不需要解释重试链的回答。未来轮次、歧义 ID、缺少异步交付、负面证据等不模拟。其余输入仍照常进入严格审计。
4. 对可模拟回答，取所有引用的最晚可用时刻。并行调用的等待取最大值，不能相加。只允许显式异步调用造成需要等待的差值。记录一个造成最大延迟的调用位置。旧 `replay_wait_jsonl` 在触及下一轮时间或超过 60 秒时保持不动；`replay_wait_partial_jsonl` 会钳制在 `next_turn` 之前 1ms 以便挽回更早交付的引用。
5. 每档均从原始轨迹开始运行完整严格审计，包括隐私、失败恢复和时序约束，不根据迟交数推算 GO。details 最多列 100 项，omitted 记录未展示数量。row 是去掉空行后的记录序号，turn 与 critical_call 均从 1 起。没有定位时为 0。策略统计在截断前生成。

预算超限时，时序复审保持原回答不变。成本口径严格区分两个入口：

- **`replay_wait_partial_jsonl` 与 `compare_policies_jsonl`（`partial_delivery`，推荐）**：共用 `AnswerWaitLedgerEntry` 单回答账本。`modeled_total_ms`（及 `wait_upper_ms`）严格等于各回答实际推进时长之和（绝不将超时上限重复叠加！）；`timeout_cost_ms` 是超时回答实际消耗的推进时长，是 `modeled_total_ms` 的**子集**（恒满足 `0 <= timeout_cost_ms <= modeled_total_ms`）。若有额外业务惩罚，必须单独记录在 `extra_penalty_ms` / `extra_penalty_unit` / `extra_penalty_basis`（默认 `0` / `"none"` / `"none"`），绝不叠入耗时。截止原因四分列：`delivered_complete`（交付齐备）、`budget_exhausted`（预算耗尽）、`next_turn_interrupted`（下一轮中断）、`unsimulatable`（不可模拟）。
- **`replay_wait_jsonl`（`legacy_all_or_nothing`，旧兼容入口）**：保持原有口径与标签（`wait_upper_ms` 仅计预算内等齐回答，`modeled_total_ms` 另加超时数 × 完整预算），仅用于兼容历史 `verify_wait.mjs` 回归，不与 `partial_delivery` 混用。

### 主张边界与首次交付语义

- **逻辑主张原子性（`claim_boundary_contract: "logical_claim_id_per_answer"`）**：同一回答内相同的非空 `claim_id` 合并为一个逻辑主张；空 `claim_id` 条目按位置独立；跨回答/跨记录复用同名 `claim_id` 相互独立。`count_claim_readiness` 与 `delay_claim_on_partial` 同步执行该契约，将一条主张拆成两条同名记录与合并写两条 `call_ids` 的 `ready_claims` / `blocked_claims` / `deferred_claims` / `pareto_optimal` 完全一致。
- **首次交付触发（`wait_trigger_mode: "first_new_late_delivery"`）**：`wait_first_delivery_280ms` 等待首个**新增迟到交付**（`delivered_at > answer_at`，上限 280 ms），而非已经先到齐的旧调用；若一份已先到齐且另一份在 +2000 ms 交付，仍会等待至 280 ms 超时并标记 `budget_exhausted`。

### 配对误差与实测对照

- `scripts/lib/paired_metrics.mjs` 强制按稳定匿名 `(scenario_id, repeat_index)` 绑定预测与实测（绝不按排序位置配对），对重复键、缺失配对或预算不一致直接报错；分别汇报 `max_paired_abs_delta_ms`、`mean_paired_abs_delta_ms`、`quantile_p50_delta_ms` 与 `quantile_p95_delta_ms`。未执行组一律输出 `null`。独立计时的两次运行包含 OS 定时器与事件循环调度噪声，不能归因于算法本身。
- `scripts/demo_staged_async_prediction.mjs` 在执行任何等待策略前先冻结 `frozen_p90_budget_ms` 与逐场景预测，并实际执行全部 5 组策略（`immediate_answer`、`wait_first_delivery_280ms`、`fixed_wait_500ms`、`percentile_budget_p90`、`wait_all_required`），同时保留未执行组（`fixed_wait_2000ms`）与不可模拟组（`timeout_then_retry_500ms`）。

### 仓外开源 Agent 验证（自建接入）

- `integration/external_pocketflow/` 固定了 MIT 许可的 `The-Pocket/PocketFlow`（SHA `f74d023f93607b8c3268133339a5e532a949898c`），通过最小补丁接入 Python 版 `TrajectLintRecorder`，离线完成：缺失元数据拒不伪造（`HOLD` + `R08-UNVERIFIABLE-EVIDENCE`）→ 未修复故障发现与因果定位 → 最小复现 → 策略模拟 → 切换等待策略重新执行验证。
- 分类声明：`maintainer_instrumented_external_oss_example`（**自建接入**，非仅格式兼容，且 `independent_third_party_adoption: 0`）。
- 一键复现：`node scripts/verify_external_pocketflow.mjs`。

### 可选纯 MoonBit 结构化主张-证据字段绑定 API（`field_binding.mbt`）

- 在不改动既有公开接口与默认 `R08` / `GO` / `HOLD` 语义的前提下，新增独立可选入口 `verify_field_bindings` 与 `verify_field_bindings_json`（及可选 JS/WasmGC 桥导出 `verify_field_bindings`）。
- 输入为预解析的类型化字段（`int`、归一化定点 `decimal`、`bool`、`enum`、`unknown`）与显式引用/主张绑定，分别输出 `temporal_available_ok`、`citation_matching_ok`、`value_consistency_ok`、匿名原因码与 `task_completion_rate_bps` / `abstention_rate_bps`（零原始 ID/值回显）。
- **边界说明**：结构化字段一致性仅验证类型化记录之间的绑定与精确值一致，**不能证明模型内部实际使用过证据**，不构成通用自然语言事实核查；仓外消费者与双后端/Python 参考对照见 `integration/field_binding_consumer/` 与 `node scripts/verify_field_binding_contract.mjs`。

模型未模拟排队、取消、资源争用、后续事件重排、重新生成答案或用户反馈；不构成上线延迟预测。模拟 GO 不证明原记录可发布或回答属实。

## 现场测量超时开销

在离线复验包内运行 `node experiment.mjs`。它并发读取本地合成订单，用定时器模拟交付，在同一个交付事件上比较直接回答、等待 100 ms、等待 500 ms 三种行为。每个有预算的分支等到结果交付或定时器触发，随后返回同一条预设回答。共 4 轮，每轮 24 个请求。运行结束后生成 trials 目录，内含三份 JSONL 与 results.json。可将这些文件分别拖入离线网页。

`observed_total_extra_ms` 为所有回答相对直接回答的额外耗时之和，不是墙钟耗时。`observed_p95_extra_ms` 是按请求排序的第 95 百分位数。定时器精度、调度与文件读取均受运行环境影响，可能出现超时回调晚于预算、模型和实测不一致。脚本独立按单调时钟比较先后，核对 CLI 和 WasmGC 的严格裁决，不要求机器跑出指定性能。它不调用外部服务，不含模型推理或第三方日志。

## 可复现性

此功能在 0.2.0 发布后加入仓库，未随该版 Mooncakes 包发布。源码复验：

```sh
moon build --target js --release
moon build --target wasm-gc --release
node scripts/build_lab.mjs
node scripts/verify_wait.mjs
```

独立预期通过 BigInt 纳秒差值计算，包含 18 个边界输入和 120 个固定种子生成的输入。按预算独立构造对照轨迹，再与严格审计比较。验证范围还有倒序、空输入、重复键、重复 ID、下一轮阻断、迟交叠加隐私及超限。自建回归不能当作真实效果评估。

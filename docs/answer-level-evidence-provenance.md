# Answer-level Evidence Provenance（回答级证据追溯）技术设计规范

> **状态说明**：**Phase 2 技术设计文档 — 规划中（Planned），在 `v0.2.0` 中尚未实现。**  
> 本规范用于指导下一阶段纯 MoonBit 原生实现。所有新增规则、类型与复杂度分析均对照当前 `v0.2.0` 架构（`types.mbt` / `parser.mbt` / `auditor.mbt` / `reporter.mbt`）与黑客松四个历史评分维度制定，不宣称已完成编码或达到官方获奖线。

---

## 1. 动机与范围边界

### 1.1 当前 `v0.2.0` 的结构性盲区

`v0.2.0` 的 `R02-ORPHAN-REF` 只检查**轨迹级** `Trajectory.referenced_call_ids` 是否出现在同轨迹的任意工具调用集合中，而 `R01-AFTER-ASSISTANT` 只检查**同一轮内**工具调用的 `finished_at <= turn.timestamp`。这会导致一个关键的跨轮因果漏检：

```text
Turn 1 (user,      10:00:00Z): 请查一下 A 和 B 的结果。
Turn 2 (assistant, 10:00:04Z): 结论是 X。（引用 call_b）
Turn 3 (user,      10:00:10Z): 继续。
Turn 4 (assistant, 10:00:15Z): 已补充。（执行 call_b: 10:00:11Z → 10:00:13Z）
```

在 `v0.2.0` 中：
- `call_b` 全局存在 → `R02-ORPHAN-REF` **放行**。
- Turn 4 内 `10:00:11Z <= 10:00:13Z <= 10:00:15Z` → `R01-AFTER-ASSISTANT` **放行**。
- 实际语义矛盾：Turn 2 的回答在 `10:00:04Z` 就引用了 `10:00:13Z` 才完成的 `call_b`（**未来证据引用 / Future Evidence Violation**）。

### 1.2 职责边界与非承诺

| 维度 | `trajectlint` Phase 2（本规范） | 同账号 `TraceCheck` |
| :--- | :--- | :--- |
| 核心判定对象 | 每条回答（或声明）所引用工具调用的**存在性、可用时间、执行状态与重试恢复链** | 引文字符串是否逐字出现在同一次运行先前打开的快照 **UTF-8 字节区间** 内 |
| 不承诺的能力 | **不证明**事实正确性、语义蕴含（entailment）、模型内部确实“阅读”了该来源 | 不做因果时间戳、失败重试链、多源隐私脱敏与发布门禁 |
| 交付关系 | 独立模块 `provenance.mbt`（零外部依赖，纯 MoonBit） | 独立仓库与独立 Mooncakes 包，不重复申报 |

---

## 2. 形式化时间语义（Formal Time Semantics）

在写规则之前，先严格定义四类真实 Agent 执行语义，避免把合法并行或后台任务误报为因果错误。

### 2.1 可用时间函数 $t_{\text{avail}}(c)$

对任意工具调用 $c$，设其开始时间为 $t_{\text{start}}(c)$，完成时间为 $t_{\text{finish}}(c)$，可选的异步结果投递时间为 $t_{\text{deliver}}(c)$，执行模式为 $\text{mode}(c) \in \{\text{Sync}, \text{Async}\}$。定义：

$$
t_{\text{avail}}(c) = \begin{cases}
t_{\text{finish}}(c), & \text{if } \text{mode}(c) = \text{Sync} \\
\max\bigl(t_{\text{finish}}(c),\, t_{\text{deliver}}(c)\bigr), & \text{if } \text{mode}(c) = \text{Async} \land t_{\text{deliver}}(c)\text{ 已提供} \\
\bot\ (\text{unknown}), & \text{if } \text{mode}(c) = \text{Async} \land t_{\text{deliver}}(c)\text{ 缺失}
\end{cases}
$$

对于异步调用生命周期，有效约束为：

$$
t_{\text{start}}(c) \le t_{\text{finish}}(c) \le t_{\text{deliver}}(c)
$$

若缺少 $t_{\text{deliver}}(c)$，不得静默回退为 $t_{\text{finish}}(c)$，因为后台任务“完成执行”不等于“已投递给回答轮次可见”；此时应将该引用标为 `Unverifiable(MissingDeliveryTimestamp)`。

### 2.2 同步与异步对比

- **同步调用（`Sync`，默认值）**：在发起它的轮次内阻塞执行。除回答可见性约束外，还保持 `v0.2.0` 的 `R01-AFTER-ASSISTANT`（`finished_at <= host_turn.timestamp`）。
- **异步调用（`Async`）**：允许在 Turn $i$ 发起（`started_at` 在 Turn $i$ 的用户锚点之后），在 Turn $j > i$ 之后完成并由 `delivered_at` 投递。Turn $i$ **不能**在 `delivered_at` 之前引用它作为 `Supporting` 证据；Turn $k$（若 $t_{\text{turn}}(k) \ge t_{\text{avail}}(c) - \Delta_{\text{skew}}$）可以合法引用它。

### 2.3 合法并行（Parallel Execution）

多工具并行调用是现代 Agent 的正常行为（如同时并发抓取两个文档 URL）。新增：
- 调用级可选字段 `parallel_group : String?`：同一 `turn` 内拥有**相同非空 `parallel_group`** 的调用允许时间区间重叠，不触发 `R01-CALL-OVERLAP`。
- 配置项 `allow_parallel_calls : Bool`（默认 `false` 保持 `v0.2.0` 严格兼容）：设为 `true` 时全局允许同轮调用重叠（仍保留 `R01-CALL-INVERTED`、`R01-BEFORE-USER`、`R01-AFTER-ASSISTANT`）。
- 对引用校验而言，并行调用之间互不阻断，只要各自的 $t_{\text{avail}}(c) \le t_{\text{turn}}(a) + \Delta_{\text{skew}}$ 即满足可见性。

### 2.4 时钟偏差容忍 $\Delta_{\text{skew}}$（Clock Skew）

跨节点采集日志可能存在毫秒级 NTP 漂移。引入配置项 `max_clock_skew_ms : Int64`（默认 `0L`，单位毫秒，要求 `>= 0L`）。对于回答 $a$（时间戳 $t_a$）引用调用 $c$（可用时间 $t_c$）：

$$
\text{delta} = t_c - t_a
$$

- 若 $\text{delta} \le 0$：**严格因果有效**（无告警）。
- 若 $0 < \text{delta} \le \Delta_{\text{skew}}$：**在容忍窗口内**，不判为 `P0` 违规，但发射一条 `P2Info`（`R08-CLOCK-SKEW-TOLERATED`），防止静默掩盖系统漂移。
- 若 $\text{delta} > \Delta_{\text{skew}}$：**未来证据违规**，触发 `P0`（`R08-FUTURE-EVIDENCE`）。

---

## 3. MoonBit 原生数据模型

所有新增类型与字段放在独立模块 `provenance.mbt`（或追加到 `types.mbt` 并由 `provenance.mbt` 实现逻辑），保持纯 MoonBit 零外部依赖，兼容 `wasm-gc` / `js` / `wasm`。

```moonbit
///|
/// Execution mode of a tool call for availability semantics.
#derive(Eq, Debug)
pub(all) enum CallExecutionMode {
  Sync
  Async
}

///|
/// Semantic role of a citation attached to an assistant answer.
#derive(Eq, Debug)
pub(all) enum ClaimRole {
  Supporting       // Answer relies on the call as positive evidence (must succeed or be recovered)
  NegativeEvidence // Answer explicitly cites a failure/404 as evidence of absence/error
}

///|
/// Answer-level provenance link declared on an assistant Turn.
#derive(Eq, Debug)
pub(all) struct AnswerCitation {
  claim_id : String          // Optional logical claim handle (never echoed raw in reports)
  call_ids : Array[String]   // One or more referenced tool call IDs
  role : ClaimRole           // Defaults to Supporting
}

///|
/// Reasons why a citation or answer cannot be conclusively verified.
#derive(Eq, Debug)
pub(all) enum UnverifiableReason {
  LegacyNoCitations        // Trajectory/turn has no answer-level `citations` field
  MissingAnswerTimestamp   // Assistant turn timestamp failed RFC 3339 parsing
  MissingCallTimestamp     // Referenced call has invalid/missing started_at or finished_at
  MissingDeliveryTimestamp // Async call lacks `delivered_at`
  AmbiguousRetryTarget     // Fallback retry matching found non-unique/empty URL target
  UnscopedLegacyRef        // Trajectory-level `referenced_call_ids` has no turn binding
}

///|
/// Three-state provenance verification verdict (strictly separates Unverifiable from Verified).
#derive(Eq, Debug)
pub(all) enum ProvenanceStatus {
  Verified
  Unverifiable(UnverifiableReason)
  Failed(String) // Rule ID, e.g. "R08-FUTURE-EVIDENCE"
}

///|
/// Per-report summary counters for answer-level provenance coverage.
#derive(Eq, Debug)
pub(all) struct AnswerProvenanceSummary {
  total_assistant_turns : Int32
  turns_with_citations : Int32
  verified_citations : Int32
  unverifiable_citations : Int32
  failed_citations : Int32
  clock_skew_tolerated_count : Int32
}
```

### 3.1 现有结构体增量字段（全部带安全默认值）

- `ToolCall` 新增：
  - `execution_mode : CallExecutionMode`（JSON `"execution_mode"`: `"sync"` | `"async"`，缺省 `Sync`）
  - `delivered_at : String`（JSON `"delivered_at"`，仅 `Async` 使用，缺省 `""`）
  - `retry_of : String`（JSON `"retry_of"`，显式指向被重试的前序 `call_id`，缺省 `""`）
  - `parallel_group : String`（JSON `"parallel_group"`，同轮合法并行组标识，缺省 `""`）
- `Turn` 新增：
  - `citations : Array[AnswerCitation]`（JSON `"citations"`，缺省 `[]`）
- `AuditConfig` 新增：
  - `max_clock_skew_ms : Int64`（缺省 `0L`）
  - `allow_parallel_calls : Bool`（缺省 `false`）
  - `require_answer_citations : Bool`（缺省 `false`；设为 `true` 时将 `Unverifiable(LegacyNoCitations)` 从 `P2` 升为 `P1` 阻断警告）
- `AuditReport` 新增：
  - `provenance : AnswerProvenanceSummary`（保持现有字段不变，JSON 追加 `"provenance": {...}`）

---

## 4. 规则规范 (`R08-*`) 与错误恢复语义

| Rule ID | Severity | 触发条件 | 定位格式（零回显） |
| :--- | :---: | :--- | :--- |
| `R08-ORPHAN-ANSWER-REF` | **P0** | 回答的 `citations` 引用了同轨迹中不存在的 `call_id` | `turn[k].citations[j]` |
| `R08-FUTURE-EVIDENCE` | **P0** | `t_avail(c) - t_turn(a) > max_clock_skew_ms`（含跨轮未来引用） | `turn[k].citations[j]` |
| `R08-INVALID-ASYNC-LIFECYCLE` | **P0** | `Async` 调用的 `delivered_at < finished_at` 或格式非法 | `turn[k].call[c].delivered_at` |
| `R08-RETRY-CYCLE` | **P0** | `retry_of` 链存在环、自引用、指向不存在的 `call_id`，或重试 `started_at < prev.finished_at` | `turn[k].call[c].retry_of` |
| `R08-FAILED-EVIDENCE` | **P0** | `Supporting` 角色引用了 `Failed`/`Partial` 调用且在回答时间之前**无有效成功恢复** | `turn[k].citations[j]` |
| `R08-STALE-FAILED-REF` | **P1** | `Supporting` 角色直接引用了失败调用 `c_fail`，尽管存在更早于回答完成的成功重试 `c_ok`（建议改绑到 `c_ok`） | `turn[k].citations[j]` |
| `R08-CLOCK-SKEW-TOLERATED` | **P2** | `0 < t_avail(c) - t_turn(a) <= max_clock_skew_ms` | `turn[k].citations[j]` |
| `R08-UNVERIFIABLE-EVIDENCE` | **P2**（严格模式 **P1**） | 因缺少 `citations`、时间戳缺失或 `Async` 缺 `delivered_at` 无法完成证明 | `turn[k]` / `turn[k].citations[j]` |

### 4.1 错误恢复判定（Retry Recovery Chain）

当 `Supporting` 引用指向状态非 `Success` 的调用 $c_0$ 时，按以下优先级判断在回答时间 $t_a$ 之前是否已完成有效恢复：

1. **显式 `retry_of` 链（优先）**：
   - 沿反向邻接表 `retries_of[id]` 做有界遍历（带 `visited` 集合防环）。
   - 若发现自环或成环 → 报 `R08-RETRY-CYCLE`（P0）。
   - 若存在后继调用 $c_r$ 满足：`c_r.status == Success`、$c_r$ 内容有效（非截断/非 SPA 空壳/HTTP 2xx-3xx）、$t_{\text{start}}(c_r) \ge t_{\text{finish}}(c_0)$、且 $t_{\text{avail}}(c_r) \le t_a + \Delta_{\text{skew}}$ → 判定为**已恢复**，对直接引用 $c_0$ 发 `R08-STALE-FAILED-REF`（P1，而非 P0）。
2. **隐式同目标有序回退（兼容无 `retry_of` 旧日志）**：
   - 仅当 $c_0.\text{url} \ne \text{""}$ 时，在按 `(tool_name, url)` 分桶且已按 `started_at` 排序的成功调用列表中二分查找第一个满足 $t_{\text{start}}(c_r) \ge t_{\text{finish}}(c_0)$ 的有效成功调用。
   - 若该调用满足 $t_{\text{avail}}(c_r) \le t_a + \Delta_{\text{skew}}$ → 视为已恢复（发 `R08-STALE-FAILED-REF`）；否则仍报 `R08-FAILED-EVIDENCE`（P0）。
   - 若 $c_0.\text{url} == \text{""}$ 且无显式 `retry_of` → 标为 `Unverifiable(AmbiguousRetryTarget)`，不随意用其他无关成功调用抵消失败。
3. **`NegativeEvidence` 例外**：
   - 若回答的 `AnswerCitation.role == NegativeEvidence`（例如“该旧文档接口返回 404，无法访问”），允许引用 `Failed` 调用，但**仍须**满足存在性与 $t_{\text{avail}}(c) \le t_a + \Delta_{\text{skew}}$（不能在调用完成前预知它返回 404）。

---

## 5. 算法与复杂度分析

采用**每轨迹两遍扫描（Two-pass per Trajectory）**，保证与现有 `audit_trajectories` 线性可组合：

- 设单轨迹轮次数为 $T$，工具调用总数为 $C$，回答级引用条数为 $R$，最大重试链长度 $L \le C$。

### 5.1 伪代码（MoonBit 风格）

```moonbit
struct IndexedCall {
  call : ToolCall
  turn_idx : Int32
  call_pos : Int32
  start_ms : Int64?
  finish_ms : Int64?
  avail_ms : Int64? // None if invalid ts or Async without delivered_at
  valid_success : Bool
}

// Pass 1: Build per-trajectory indices -> O(C)
//   - call_index : Map[String, IndexedCall]
//   - retry_children : Map[String, Array[String]]   // parent_id -> child retry IDs
//   - success_by_target : Map[String, Array[IndexedCall]] // "(tool_name, url)" -> sorted list
// Validate async lifecycle (R08-INVALID-ASYNC-LIFECYCLE) and retry_of cycles/order (R08-RETRY-CYCLE).

// Pass 2: For each assistant turn k with parsed turn_ms -> O(T + R)
//   If turn.citations is empty:
//     record Unverifiable(LegacyNoCitations)
//     continue
//   For each citation j in turn.citations:
//     For each call_id in citation.call_ids:
//       1. Lookup in call_index -> missing => R08-ORPHAN-ANSWER-REF (P0)
//       2. Check turn_ms and avail_ms -> missing => Unverifiable(...)
//       3. Compare delta = avail_ms - turn_ms:
//          - delta > max_clock_skew_ms => R08-FUTURE-EVIDENCE (P0)
//          - 0 < delta <= max_clock_skew_ms => R08-CLOCK-SKEW-TOLERATED (P2)
//       4. If citation.role is Supporting && !ic.valid_success:
//          - Check explicit retry_children BFS (with memoized reachability)
//          - Else check binary search in success_by_target[(tool_name, url)]
//          - Recovered before turn_ms => R08-STALE-FAILED-REF (P1)
//          - Not recovered => R08-FAILED-EVIDENCE (P0)
//       5. Otherwise => ProvenanceStatus::Verified
```

### 5.2 时间与空间复杂度

| 步骤 | 时间复杂度 | 空间复杂度 | 说明 |
| :--- | :--- | :--- | :--- |
| Pass 1 索引构建 | $O(C)$ | $O(C)$ | 哈希表按 `call_id` 与 `(tool_name, url)` 建索引 |
| `retry_of` 环检测 | $O(C)$ | $O(C)$ | 三色 DFS（`Unvisited / Visiting / Done`） |
| 按目标成功调用排序 | $O(C \log C)$（已按时间有序时退化为 $O(C)$） | $O(C)$ | 支持同 URL 高频重试 |
| Pass 2 引用校验 | $O(R \cdot \log C)$（带显式 `retry_of` 记忆化后均摊 $O(R + C)$） | $O(1)$ 额外空间 | 每个引用做常数次查表与最多一次二分 |
| **总计（单轨迹）** | **最坏 $O(T + C \log C + R)$** | **$O(C + R)$** | 对 1,000 条级轨迹仍为亚秒级 |

---

## 6. 向后兼容性与隐私不变量

1. **100% 向后兼容**：
   - 所有新增 JSON 字段均可选，缺失时解析为安全默认值（`Sync`、`""`、`[]`、`0L`、`false`）。
   - `v0.2.0` 全部 50 项 MoonBit 单测、8 项 CLI 测试、85/87 外部回归脚本在默认配置下结果完全不变。
   - **重要**：向 `AuditReport` 追加 `provenance` 字段会变更 `pkg.generated.mbti`（属于次版本 `v0.3.0` 新增公开字段，而非 `v0.2.0` 破坏性修改）。
2. **CLI 白名单同步**：
   - `cli.mjs` 的 `fields()` 必须显式放行新增字段，并对所有新标识符（`call_ids`、`claim_id`、`retry_of`、`parallel_group`）执行 `redact(v) === v` 检查，含已识别敏感信息直接以退出码 `2` 拒绝。
3. **报告零回显不变量**：
   - 诊断 `location` 只使用 `turn[k].citations[j]`、`turn[k].call[c].delivered_at`、`turn[k].call[c].retry_of` 等 1-based 序号。
   - 诊断 `message` 绝不拼接原始 `call_id`、`claim_id`、`parallel_group` 或 URL。

---

## 7. “无法验证”（Unverifiable）三态真值处理

必须严格区分三类状态，**绝不把“缺证据无法验证”静默当作“已验证通过”**：

| 状态 | 含义 | 是否计入 `verified_citations` | 默认 `verdict` 影响 |
| :--- | :--- | :---: | :--- |
| `Verified` | 引用存在、时间可用且状态合法（含 `NegativeEvidence`） | 是 | `GO` |
| `Unverifiable(reason)` | 缺少回答级引用字段、时间戳或 `Async` `delivered_at`，证据不足 | **否**（计入 `unverifiable_citations`） | 默认发射 `P2Info`（允许旧数据平滑迁移）；开启 `require_answer_citations=true` 时升为 `P1` |
| `Failed(rule_id)` | 证据充分但证明存在因果、引用或恢复矛盾 | **否**（计入 `failed_citations`） | 按规则等级 `P0` 直接 `HOLD`、`P1` 扣分 |

同时，在 Markdown 与 JSON 报告中必须**显式并列**展示 `verified_citations`、`unverifiable_citations` 与 `failed_citations`，防止消费端误把“旧格式无引用（`unverifiable=100%`）”当成“已通过回答级溯源证明”。

---

## 8. Phase 2 验证矩阵与四维黑客松对齐

### 8.1 Phase 2 必测用例矩阵（实现时先红后绿）

| 用例类型 | 场景 | 预期结果 |
| :--- | :--- | :--- |
| **未来证据拦截** | Turn 2 回答引用 Turn 4 完成的 `call_b`（全局 ID 存在、各自轮内时间合法） | `R08-FUTURE-EVIDENCE` (P0)，`HOLD` |
| **合法异步调用** | Turn 2 发起 `Async` `call_a`，Turn 3 完成并 `delivered_at` 在 Turn 4 前，Turn 4 引用 | `Verified`，`GO` |
| **异步缺投递时间** | `Async` 调用无 `delivered_at` | `Unverifiable(MissingDeliveryTimestamp)`，不计入 `Verified` |
| **合法并行调用** | 同轮两调用共享 `parallel_group: "g1"` 且时间重叠 | 无 `R01-CALL-OVERLAP`，双引用均 `Verified`，`GO` |
| **时钟偏差容忍** | `avail_ms - turn_ms == 50ms`，`max_clock_skew_ms == 100ms` | `R08-CLOCK-SKEW-TOLERATED` (P2)，`GO` |
| **时钟偏差越界** | `avail_ms - turn_ms == 150ms`，`max_clock_skew_ms == 100ms` | `R08-FUTURE-EVIDENCE` (P0)，`HOLD` |
| **显式重试恢复** | `c1` 失败 → `c2`（`retry_of: "c1"`）在回答前成功；分别测引用 `c2` 与引用 `c1` | 引 `c2` 为 `Verified`；引 `c1` 为 `R08-STALE-FAILED-REF` (P1) |
| **重试环路拦截** | `c1.retry_of = "c2"`，`c2.retry_of = "c1"` | `R08-RETRY-CYCLE` (P0)，`HOLD` |
| **负面证据合法引用** | 回答引用 `404` 失败调用并标记 `role: NegativeEvidence` | `Verified`，`GO` |
| **旧格式平滑兼容** | 无 `citations` 字段的 `v0.2.0` 轨迹（默认 vs `require_answer_citations=true`） | 默认 `GO` 且 `unverifiable_citations > 0`；严格模式发 `P1` |
| **零回显安全不变量** | 含 `SENTINEL_CALL` / `SENTINEL_CLAIM` 的失败引用报告 | Markdown 与 JSON 均不含原始哨兵字符串 |

### 8.2 对照官方四个历史评分维度的工程映射（内部目标 90/100，非官方获奖线）

| 历史评分维度（权重参考） | Phase 1 已落地工作 | Phase 2 本设计规划增益 | 当前主要短板 |
| :--- | :--- | :--- | :--- |
| **工程深度与实现强度 (25)** | 关闭 `quarter14` 3 项真实写出漏检；统一 `scan_secrets_unified`；完善 `verify_external.mjs` 与 3 库联合消费工程 | 纯 MoonBit 两遍索引与三色 DFS 重试链验证；异步/并行/时钟偏差形式化建模 | 仍需完成 Phase 2 编码及大规模轨迹内存/耗时实测 |
| **技术贡献与攻关 (25)** | RFC 8259 键名解码（含 `\uXXXX` 代理对）与递归 JSON 值扫描；精确占位符与空赋值保护策略 | 回答级证据追溯与三态真值模型（区分 `Verified` / `Unverifiable` / `Failed`） | 需在答辩中清晰对比自研解析与组合外部库的权衡 |
| **生态增量 (25)** | 将 `moon_scrub@0.5.2` + `mooneval@0.2.2` + `trajectlint@0.2.0` 接入 `integration/` 并纳入 CI；明确与 `TraceCheck` 边界 | 填补单靠步骤匹配或正文脱敏无法捕捉的“跨轮未来证据引用”缺口 | **最大缺口**：尚未发布至 `mooncakes.io`，暂无外部独立项目真实采用记录 |
| **开发与验证能力 (25)** | TDD 先红后绿留证；CI 显式构建 JS 桥、跑 CLI、6 组外部脚本（检查 `pass`/`residual`/`echo`）及三库集成；版本/定位规则统一 | 11 类正反控制测试矩阵与三态覆盖统计 | 需积累真实连续日志上的盲测与跨日期持续维护提交记录 |

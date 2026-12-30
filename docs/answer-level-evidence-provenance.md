# Answer-level Evidence Provenance（回答级证据追溯）技术设计规范

> **状态说明**：**Phase 2 已实现并已验证（纯 MoonBit 原生实现于 `provenance.mbt`，`auditor.mbt` `R05-STATUS-CONFLICT` 已优化至 $O(C)$，零破坏旧公共 API）。**  
> 本规范对照黑客松四个历史评分维度制定，目标为冲击季度一等奖（内部 90/100 目标，不声称已达到官方获奖线）。

---

## 1. 动机与核心反例

### 1.1 `v0.2.0` 的跨轮未来证据盲区

`v0.2.0` 的 `R02-ORPHAN-REF` 只检查**轨迹级** `Trajectory.referenced_call_ids` 是否出现在同轨迹任意工具调用中；`R01-AFTER-ASSISTANT` 只检查**同一轮内**调用的 `finished_at <= turn.timestamp`。

考虑如下最小两轮反例：

```text
Turn 1 (user,      10:00:00Z): 请查一下 docs A 和 docs B。
Turn 2 (assistant, 10:00:04Z): 根据 docs B 得出结论 X。（回答级引用: call_2；本轮执行 call_1: 10:00:01Z→10:00:03Z）
Turn 3 (user,      10:00:10Z): 继续补充。
Turn 4 (assistant, 10:00:15Z): 已补充。（本轮执行 call_2: 10:00:11Z→10:00:13Z）
referenced_call_ids: ["call_1", "call_2"]
```

- **旧版 `v0.2.0` 结果**：`call_1` 与 `call_2` 全局存在，且各自所在轮内时间均合法 → **`GO (100/100)`**（误放行）。
- **Phase 2 严格模式结果**：Turn 2 的回答（`10:00:04Z`）引用了 `10:00:13Z` 才可用的 `call_2` → **`HOLD`**，定位至 `turn[2].citations[1].call[1]`，规则 `R08-FUTURE-EVIDENCE`（P0），明确给出可用时间晚于回答时间 `9000 ms` 且来自后续轮次。
- **正对照**：Turn 4（`10:00:15Z`）引用 Turn 2 已交付的 `call_1`（`10:00:03Z`）→ **`Verified` / `GO`**。

### 1.2 职责边界与非承诺

| 维度 | `trajectlint` Phase 2（本规范） | 同账号 `TraceCheck` |
| :--- | :--- | :--- |
| 核心判定对象 | 每条回答所引用工具调用的**存在性、可用时间、执行模式（同步/异步）、合法并行与重试恢复链** | 引文字符串是否逐字出现在同一次运行先前打开的快照 **UTF-8 字节区间** 内 |
| 不承诺的能力 | **不证明**事实正确性、语义蕴含（entailment）、模型确实“阅读”了来源内容 | 不做因果时间戳、失败重试链、多源隐私脱敏与发布门禁 |
| 交付关系 | 本仓独立模块 `provenance.mbt`（零外部依赖，纯 MoonBit） | 独立仓库与独立 Mooncakes 包，不重复申报 |

---

## 2. 形式化时间语义

对工具调用 $c$，设开始时间 $t_{\text{start}}(c)$、完成时间 $t_{\text{finish}}(c)$、可选异步投递时间 $t_{\text{deliver}}(c)$、执行模式 $\text{mode}(c) \in \{\text{Sync}, \text{Async}\}$。

### 2.1 可用时间函数 $t_{\text{avail}}(c)$

$$
t_{\text{avail}}(c) = \begin{cases}
t_{\text{finish}}(c), & \text{if } \text{mode}(c) = \text{Sync} \\
\max\bigl(t_{\text{finish}}(c),\, t_{\text{deliver}}(c)\bigr), & \text{if } \text{mode}(c) = \text{Async} \land t_{\text{deliver}}(c)\text{ 有效} \\
\bot\ (\text{unknown}), & \text{if } \text{mode}(c) = \text{Async} \land t_{\text{deliver}}(c)\text{ 缺失或非法}
\end{cases}
$$

异步生命周期约束：$t_{\text{start}}(c) \le t_{\text{finish}}(c) \le t_{\text{deliver}}(c)$。缺 $t_{\text{deliver}}(c)$ 时不得回退为 $t_{\text{finish}}(c)$，应标记为 `Unverifiable(MissingDeliveryTimestamp)`。

### 2.2 同步、异步、并行与时钟偏差

- **同步（`Sync`，默认）**：受本轮 `R01-AFTER-ASSISTANT` 约束，且**不得**在更早轮次（`call.turn_pos > answer.turn_pos`）被引用，即便时间戳相同。
- **异步（`Async`）**：允许在 Turn $i$ 发起、Turn $j \ge i$ 后完成并投递；从基础 `R01-AFTER-ASSISTANT` 与 `R01-CALL-OVERLAP` 中豁免（仍检查 `R01-CALL-INVERTED`、`R01-BEFORE-USER`、`R08-INVALID-ASYNC-LIFECYCLE` 与 `R08-FUTURE-EVIDENCE`）。
- **合法并行（`parallel_group` / `allow_parallel_calls`）**：同轮内共享非空 `parallel_group` 的调用或全局开启 `allow_parallel_calls` 时，豁免 `R01-CALL-OVERLAP`；各自引用仍独立校验 $t_{\text{avail}}(c) \le t_{\text{turn}}(a) + \Delta_{\text{skew}}$。
- **时钟偏差容忍（`max_clock_skew_ms >= 0L`，默认 `0L`）**：
  - $\text{delta} = t_{\text{avail}}(c) - t_{\text{turn}}(a)$；
  - $\text{delta} \le 0$：严格有效；
  - $0 < \text{delta} \le \Delta_{\text{skew}}$：容忍但发 `P2Info`（`R08-CLOCK-SKEW-TOLERATED`）；
  - $\text{delta} > \Delta_{\text{skew}}$：`P0Critical`（`R08-FUTURE-EVIDENCE`）。

---

## 3. 源码兼容与并行数据模型（回应 `review-84dd55b` #1）

**兼容性精确说明（依据 `review-28dfc2e` 实测校正）**：

- **`v0.2.0` 核心 API 保持不变**：`types.mbt` 中的 `ToolCall`、`Turn`、`Trajectory`、`AuditConfig`、`AuditReport` 零改动，`integration/consumer/main.mbt` 无需修改即可编译通过。
- **Phase 2 增量 API 迁移说明（`e77b927 -> 28dfc2e+`）**：新增 `CallExecutionMode::Unspecified`、`UnverifiableReason::AmbiguousDuplicateCallId`、`AnswerProvenanceSummary.not_applicable : Bool`；直接对 `CallExecutionMode` 穷尽匹配或构造 `AnswerProvenanceSummary` 字面量的调用方需同步更新（已独立复现 `Error [0011]` 与 `Error [4044]`）。
- 所有回答级证据追溯类型与入口放在新模块 `provenance.mbt`：

```moonbit
pub(all) enum CallExecutionMode { Sync; Async }
pub(all) enum ClaimRole { Supporting; NegativeEvidence }

pub(all) struct AnswerCitation {
  claim_id : String          // 可选逻辑声明句柄（报告永不回显原值）
  call_ids : Array[String]   // 被引用的工具调用 ID 列表
  role : ClaimRole
}

pub(all) struct CallProvenanceMeta {
  call_id : String
  execution_mode : CallExecutionMode
  delivered_at : String
  retry_of : String
  parallel_group : String
}

pub(all) struct TurnProvenanceMeta {
  turn_index : Int32
  citations : Array[AnswerCitation]
}

pub(all) struct TrajectoryProvenance {
  trajectory_id : String
  call_meta : Array[CallProvenanceMeta]
  turn_meta : Array[TurnProvenanceMeta]
}

pub(all) struct ProvenanceTrajectory {
  trajectory : Trajectory
  provenance : TrajectoryProvenance
}

pub(all) struct ProvenanceConfig {
  base : AuditConfig
  max_clock_skew_ms : Int64
  allow_parallel_calls : Bool
  strict_provenance : Bool   // true => 任何必要证据不可核验均发 P0 强制 HOLD
}
```

公开函数（纯增量，不改变既有签名）：
- `ProvenanceConfig::default() -> ProvenanceConfig`（兼容模式，`strict_provenance: false`）
- `ProvenanceConfig::strict() -> ProvenanceConfig`（严格模式，`strict_provenance: true`）
- `parse_provenance_trajectory_json(String) -> Result[ProvenanceTrajectory, String]`
- `parse_provenance_jsonl(String) -> Result[Array[ProvenanceTrajectory], String]`
- `audit_provenance_trajectories(Array[ProvenanceTrajectory], config? : ProvenanceConfig) -> ProvenanceAuditReport`
- `audit_provenance_jsonl(String, config? : ProvenanceConfig) -> Result[ProvenanceAuditReport, String]`
- `render_provenance_markdown(ProvenanceAuditReport) -> String`
- `render_provenance_json(ProvenanceAuditReport) -> String`

---

## 4. 规则矩阵 (`R08-*`) 与重试恢复链

| Rule ID | Severity | 触发条件 | 零回显定位格式 |
| :--- | :---: | :--- | :--- |
| `R08-ORPHAN-ANSWER-REF` | **P0** | 回答引用了本轨迹不存在的 `call_id` | `turn[k].citations[j].call[m]` |
| `R08-ORPHAN-RETRY-REF` | **P0** | `retry_of` 指向不存在的 `call_id` | `turn[k].call[c].retry_of` |
| `R08-RETRY-ORDER` | **P0** | 重试 `started_at < parent.finished_at`（逆序/未来重试） | `turn[k].call[c].retry_of` |
| `R08-RETRY-TARGET-MISMATCH` | **严格 P0 / 兼容 P1** | `retry_of` 跨工具名或跨 URL（不纳入恢复图） | `turn[k].call[c].retry_of` |
| `R08-RETRY-CYCLE` | **P0** | `retry_of` 自环或成环 | `turn[k].call[c].retry_of` |
| `R08-FUTURE-EVIDENCE` | **P0** | `t_avail(c) - t_turn(a) > max_clock_skew_ms`，或非 `Async` 调用位于更晚轮次 | `turn[k].citations[j].call[m]` |
| `R08-INVALID-ASYNC-LIFECYCLE` | **P0** | `delivered_at` 解析失败、`delivered_at < finished_at`，或严格模式下显式 `Sync` 调用携带 `delivered_at` | `turn[k].call[c].delivered_at` |
| `R08-FAILED-EVIDENCE` | **P0** | `Supporting` 引用指向 `Failed`/`Partial`/无效正文调用，且回答时间前无有效恢复 | `turn[k].citations[j].call[m]` |
| `R08-STALE-FAILED-REF` | **P1** | `Supporting` 直接引用失败调用，但回答时间前已存在有效成功恢复（提示改绑） | `turn[k].citations[j].call[m]` |
| `R08-CLOCK-SKEW-TOLERATED` | **P2** | `0 < t_avail(c) - t_turn(a) <= max_clock_skew_ms` | `turn[k].citations[j].call[m]` |
| `R08-UNVERIFIABLE-EVIDENCE` | **严格 P0 / 兼容 P2** | 缺回答引用、无助手轮次（`not_applicable: true`）、重复 `call_id` 歧义、时间戳缺失、`Async` 缺 `delivered_at` 或无 URL 失败调用存在歧义恢复候选 | `turns` / `turn[k]` / `turn[k].citations[j].call[m]` |
| `R05-STATUS-CONFLICT`（统一恢复） | **严格 P0 / 兼容 P1** | `overall_status = "success"` 但存在未按 `(tool_name, url, 顺序, delivered_at <= last_assistant_ms + skew)` 恢复的失败/部分调用 | `overall_status` |

**恢复链优先级**：
1. 显式 `retry_of` DAG：先经三色 DFS 验环与时序合法性，再通过记忆化 DFS/后序遍历预计算每个节点可达的最早有效成功恢复可用时间 `earliest_explicit_recovery_avail[id]`（单次 $O(C)$，查询 $O(1)$）。
2. 隐式同目标有序回退（仅当 `url != ""`）：按 `(tool_name, url)` 建桶，按 `start_ms` 升序排序并预计算后缀最小可用时间 `suffix_min_avail[i]`；对未显式恢复的失败调用执行二分查找第一个 `start_ms >= finish_ms`，若 `suffix_min_avail[idx] <= t_ans + skew` 则判已恢复（发 `R08-STALE-FAILED-REF`）。
3. 歧义目标（`url == ""` 且无显式 `retry_of`）：若存在后续同 `tool_name` 的有效成功调用，标为 `Unverifiable(AmbiguousRetryTarget)`；否则判 `R08-FAILED-EVIDENCE`（P0）。
4. `NegativeEvidence`：允许引用失败/404 调用，但**仍须**满足存在性与时间可用性。

---

## 5. 诚实的算法复杂度分析（回应 `review-84dd55b` #2）

设输入总字符数 $N$、轨迹数不计入单轨迹分析或按批次总和记：轮次数 $T$、工具调用数 $C$、回答级引用展开后的边数 $R$（每条 `call_id` 计 1）。

| 阶段 | 时间复杂度 | 空间复杂度 | 说明 |
| :--- | :--- | :--- | :--- |
| JSON 与时间戳解析 | $O(N + T + C)$ | $O(N + T + C)$ | 既有 `parse_trajectory_json` + 增量元数据解析 + RFC 3339 线性解析 |
| `auditor.mbt` `R05-STATUS-CONFLICT`（**本次同步优化**） | **$O(C)$**（原为 $O(F \cdot S)$ 双层循环） | $O(C)$ | 改为按 URL 记录 `max_success_start_by_url` 哈希表，单次查表判定 |
| Pass 1：索引、异步检查、`retry_of` 3-color DFS & 记忆化 | $O(C)$ | $O(C)$ | 每个调用与每条 `retry_of` 边最多访问常数次 |
| Pass 1：`(tool_name, url)` 成功调用桶排序 + 后缀最小值 | $O(C \log C)$ | $O(C)$ | 最坏情况所有成功调用同目标时排序占 $O(C \log C)$，后缀最小值 $O(C)$ |
| Pass 2：引用校验（显式 `retry_of` 查表 + 隐式回退二分） | **最坏 $O(T + R \log C)$** | $O(R)$（输出明细） | 显式恢复与常规成功引用为 $O(1)$；若全部引用均落入同目标隐式失败回退二分，则上界为 $O(R \log C)$，**不能**无条件写成 $O(R)$ |
| **总计（单批最坏）** | **$O(N + T + (C + R) \log C)$** | **$O(N + T + C + R)$** | 实测吞吐与扩展曲线见实现后补充的 `scripts/bench_provenance.mjs` |

- `CallExecutionMode` 新增 `Unspecified`：JSON 省略 `execution_mode` 但携带 `delivered_at` 时仍统一校验并使用 `max(finished_at, delivered_at)`；严格模式禁止显式 `sync` 调用携带 `delivered_at`；`delivered_at` 非法或早于 `finished_at` 一律触发 `R08-INVALID-ASYNC-LIFECYCLE`（P0）。
- `UnverifiableReason` 新增 `AmbiguousDuplicateCallId`：批内/轨迹内重复 `call_id` 的引用**不计入 `verified_citations`**。
- `AnswerProvenanceSummary` 新增 `not_applicable : Bool`：无助手轮次时置 `true`，严格模式 `HOLD`，兼容模式发 `P2Info`。
- `auditor.mbt` 中 `R04-DUP-CONTENT` 在 FNV-1a 指纹命中后再逐字符比对原文；`R05-STATUS-CONFLICT` 按 `(tool_name, url)` 联合匹配（基础模式仍维持 `P1Warning` 兼容）。

`provenance.mbt` 中对 `delivered_at` 违规的调用同时置 `lifecycle_invalid = true`：Pass 2 仍照常检查未来证据冲突，但不再将该违规引用计入 `verified_citations`，而是计入 `failed_citations`（`Failed("R08-INVALID-ASYNC-LIFECYCLE")`），保证 `verified_citations + unverifiable_citations + failed_citations == total_citations`。

### 5.1 真实规模化与内存基准（`node scripts/bench_provenance.mjs --profile both --runs 5`）

测试环境：Windows x64、AMD Ryzen 9 8945HX（32 逻辑核）、Node.js v24.22.2、`moon 0.1.20261218 (6ec65ea 2026-12-18)`、`strict_provenance: true`。**每个规模均在独立新 Node 子进程内执行**（预热 1 次、计时 5 次取中位数，每次校验 `verdict === 'GO'` 与精确 `verified_citations`）。本轮已实施单次 `@json.parse`、共享 `Array[Char]` 与非 `collect()` 流式按行切片三项内部优化：

| 模式 | 形态 | 轨迹数 | 工具调用/引用数 | 输入字节 | 中位耗时 | 吞吐 (MiB/s) | 速率 (traj/s) | 进程峰值 RSS (KiB) |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `js-release-bridge` | batch | 100 | 600 | 278,329 | 41.76 ms | 6.36 | 2,395 | 85,484 |
| `js-release-bridge` | batch | 1,000 | 6,000 | 2,810,029 | 305.58 ms | 8.77 | 3,272 | 235,584 |
| `js-release-bridge` | batch | 5,000 | 30,000 | 14,170,029 | 1,569.81 ms | 8.61 | 3,185 | 318,940 |
| `js-release-bridge` | batch | 10,000 | 60,000 | 28,370,029 | 2,888.48 ms | 9.37 | 3,462 | 599,548 |
| `js-release-bridge` | single-long | 1 | 2,000 | 1,331,232 | 147.40 ms | 8.61 | 7 | 220,256 |
| `js-release-bridge` | longfield (160 KiB) | 16 | 16 | 2,632,051 | 798.67 ms | 3.14 | 20 | 316,792 |
| `js-debug-bridge` | batch | 10,000 | 60,000 | 28,370,029 | 3,393.51 ms | 7.97 | 2,947 | 601,072 |
| `js-debug-bridge` | longfield (160 KiB) | 16 | 16 | 2,632,051 | 946.94 ms | 2.65 | 17 | 322,640 |
| `debug-cli-e2e` | batch-cli | 100 | 600 | 278,329 | 205.05 ms | 1.29 | 488 | —（子进程未单测） |
| `debug-cli-e2e` | batch-cli | 1,000 | 6,000 | 2,810,029 | 817.66 ms | 3.28 | 1,223 | —（子进程未单测） |

- **优化前后对照（10,000 条 `js-release-bridge`）**：耗时 `3,112.61 ms` → **`2,888.48 ms`**（吞吐 `8.69` → **`9.37 MiB/s`**，提速约 **7.8%**）；进程峰值 RSS `592,540 KiB` → **`599,548 KiB`**（+1.2% 波动）。

### 5.2 流式增量审计（`ProvenanceStreamSession` — `stream.mbt` + `cli.mjs --stream`）

纯 MoonBit `ProvenanceStreamSession`（`new` / `feed_jsonl` / `finish` / `truncated_findings_count`）与全批 `audit_provenance_jsonl` **100% 语义等价**：通过全局 `global_call_ids` + `first_verified_primary`/`first_verified_extra` 延迟撤销表，在第 1 行与第 10,000 行出现重复 `call_id` 时准确将两条 `Verified` 引用均降级为 `Unverifiable` 并强制 `HOLD`（`verify_stream_equivalence.mjs` 实测 `9998 verified / 2 unverifiable`），高告警密度下保留精确 `p0/p1/p2` 与 `truncated_findings` 计数。

3 轮交替基准实测（`node scripts/bench_provenance.mjs --runs 5`，同一 10,000 行 / 60,000 调用 / 60,000 引用 / 28.37 MB 文件，每轮独立新子进程，1 预热 + 5 计时）：

| 测量口径 | 中位耗时 | 进程峰值 RSS (KiB) | 对比全批 (`469,084 KiB`) | 是否达标（RSS -20% / 时间 +10%） |
| :--- | ---: | ---: | ---: | :--- |
| `full` (`js-release-bridge`, 4 对平衡交替 `AB,BA,AB,BA`) | 2,919.14 ms | 449,500 | 基线 | — |
| `B1 byte:65536` (`js-release-bridge`, 4 对平衡交替) | 3,710.16 ms（双峰 `2,841.84..3,718.49`） | **325,876**（最低 `259,104`） | **-27.50% RSS / +27.10% 中位耗时** | RSS 达标；中位耗时受 V8/随机哈希种子双峰波动未达标 |
| `B2 b2-twopass`（含 Pass-1 读盘+扫 ID+Pass-2 64 KiB 流式，1+3 次） | **3,198.35 ms**（spread `33.52 ms`） | **350,776** | **-21.96% RSS / +9.56% 耗时** | 单进程样本同时达标（实验对照，默认仍保留 B1 供 stdin 使用） |
| `cli-bench.mjs` `full`（公平只读合同，3 次冷进程） | 3,961 ms | 340,248 | CLI 基线（较 `c282820` `6,472 ms / 512,872 KiB` 大幅下降） | — |
| `cli-bench.mjs` `stream`（公平只读合同，3 次冷进程） | 5,276 ms | **236,980** | **-30.35% RSS / +33.20% 耗时** | CLI 因双层 `JSON.parse` 校验产生额外耗时 |

*(注：Stage A 修复了只读路径误做 `structuredClone`/脱敏与流式跳过 `validateRow` 的合同差异，因此历史 `c282820` 的 `cli-bench` 数据（`6,472 ms` vs `4,725 ms`）不可再作为流式性能达标依据；上表均在完全一致的输入验证与严格语义下实测。`--redact` 写盘模式仍保持原子安全写路径。)*

### 5.3 响应 `review-0a7b710` Stage B & C：重复结构键封口、128 位快照绑定与四对平衡优化前后对照

- **Stage B（`e066929`）**：
  - `b2_twopass.mbt` 新增零 `to_array()` UTF-16 代码单元级 `check_no_duplicate_structural_keys`，覆盖 16 个结构键（含转义等价键如 `"call\u005fid"`、`"t\u0075rns"`），接入 `parser.mbt` 与 `provenance.mbt`，在 Full、B1 与 B2 三引擎上统一拒绝 `shadow`；顶层重复 `"id"` 继续交由 `eval_pipeline.mjs` 控制。
  - Pass 1/Pass 2 绑定 128 位快照长度+摘要令牌；`stream.mbt` `finish()` 在返回任何统计之前校验一致性，彻底拦截 `stale`、裸数组、伪造令牌、等长替换与 Pass-2 截断（返回空串报错）。
  - `verify_b2_diff.mjs`（18×5 + 4 重复键 + 6 快照篡改 + 2,100 截断 + 120 随机种子 + 20 逆序）与 `review-0a7b710/b2diff.mjs`（18/18 `same`、18/18 `stable`）全部通过。
- **Stage C（`d12a5c1`）**：
  - 针对 `profile.jsonl`（`to_ascii_lower` + `contains_ci` 占 32.5% CPU 样本）：在 `scanner.mbt` 增加零分配 ASCII 快速路径、`to_array()` 消除（`utf8_byte_len` / `content_fingerprint`）与预规范化静态匹配串，在 `auditor.mbt`/`provenance.mbt` 每次工具调用仅小写化一次正文；在 `b2_twopass.mbt` 用 4 路原生 32 位偏移混合哈希替代 JS 模拟 `UInt64` 乘法。
  - **四对平衡基准（`ABC,CBA,ACB,BCA` = 12 个独立新子进程，同一 10,000 行 / 28,370,029 B 样本，SHA-256 `a5de35178fc67a94f513dcfed3a50aa56831fe5b66f19b75e7c464ad344960a4`）**：

| 版本 | 模式 | 标准中位耗时 | 上中位耗时 | 标准中位 RSS (KiB) | 上中位 RSS (KiB) | 对比 Full 时间 / RSS | 逐对达标 (`<=+10%` 且 `<=-20%`) |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- | :--- |
| 优化前 (`e066929`) | A: `full` | 3,016.24 ms | — | 449,968 | — | 基线 | — |
| 优化前 (`e066929`) | B: `B1 byte:65536` | 2,946.66 ms | — | 326,566 | — | `-2.31%` / `-27.42%` | `4/4` |
| 优化前 (`e066929`) | C: `B2 old` | 5,126.66 ms | — | 373,226 | — | `+69.97%` / `-17.05%` | `0/4` |
| **优化后 (`d12a5c1`)** | A: `full` | **1,527.52 ms** | 1,535.09 ms | 616,024 | 637,544 | 基线（耗时较优化前 `-49.36%`） | — |
| **优化后 (`d12a5c1`)** | B: `B1 byte:65536` | **1,420.53 ms** | 1,425.82 ms | **282,444** | 282,752 | **`-7.00%` / `-54.15%`** | **`4/4`** (`-5.59/-52.54`, `-7.37/-55.75`, `-5.17/-42.87`, `-8.84/-56.19`) |
| **优化后 (`d12a5c1`)** | C: `b2-stream` | **1,631.56 ms** | 1,632.68 ms | **271,384** | 271,980 | **`+6.81%` / `-55.95%`** | **`4/4`** (`+5.04/-54.25`, `+8.74/-56.99`, `+9.40/-45.39`, `+4.25/-58.11`) |

  - **真实子进程 CLI 基准（5 次冷启动，进程启动至退出，`PeakWorkingSet64`，同一样本 `a5de3517…`）**：
    - 仓库 `cli.mjs --provenance-strict` (Full)：`2,678.39 ms` / `340,604 KiB`（exit `0`）
    - 仓库 `cli.mjs --provenance-strict --stream` (B1)：`2,656.28 ms` (`-0.83%`) / **`238,260 KiB` (`-30.05%`)**（exit `0`）
    - 独立发行包 `dist/cli.mjs --provenance-strict` (Full)：`2,717.33 ms` / `341,844 KiB`（exit `0`）
    - 独立发行包 `dist/cli.mjs --provenance-strict --stream` (B1)：`2,615.97 ms` (`-3.73%`) / **`237,284 KiB` (`-30.59%`)**（exit `0`）
  - **B1 双峰诊断（临时脚本，各 4 个独立进程）**：`--hash-seed=11` 为 `1,643..1,722 ms`、`--hash-seed=22` 为 `1,650..1,702 ms`、关闭并发重编译 (`--no-concurrent-recompilation`) 为 `1,984..2,031 ms`（慢约 340 ms）。优化后样本内未再出现双峰分离，因此**不将**历史双峰单一归因于哈希种子。
  - **5 类压力等价校验**：`all_unique_2000`、`dup_20pct`、`long_256_ids`、`single_traj_2000_calls`、`last_line_reverses_first` 在 Full / B1 / B2 上 **5/5 完全一致**。

### 5.4 响应 `review-a9761f8`：公开流式 API 行为矩阵、统一终点基准与 1k/10k/50k 规模曲线

- **流式 API 职责与迁移**：
  - 默认流式入口：`ProvenanceStreamSession::new`（单遍，适用于 stdin 等不可重读输入）。
  - 可重读两遍推荐入口：`B2TwoPassSession`（自动扫描重复 `call_id` + 128 位快照绑定，调用方无需手工维护重复集合）。
  - `ProvenanceStreamSession::new_with_known_dups`：标记为受信低层无快照构造器（计划于 `v0.3.0` 弃用/移除）；传入过期或不完整集合可能静默失真。
- **状态机与释放行为矩阵**：

| 场景 | `ProvenanceStreamSession` (B1) | `B2TwoPassSession` (B2) |
| :--- | :--- | :--- |
| 两遍不同分块（如 `8,191` / `32,767`） | 不适用（单遍） | **支持**（快照哈希按全局偏移累计，与分块边界无关） |
| Pass-2 字节篡改/截断/等长替换 | 不适用 | `finish()` 返回 `Err`，零可用统计 |
| 空输入 | `finish()` 发 `R00-EMPTY-DATASET` (`HOLD`) | `finish()` 发 `R00-EMPTY-DATASET` (`HOLD`) |
| `abort()` / `poison()` / `finish()` | 立即清空索引与缓冲（幂等 `abort`） | 立即清空 `seen_buckets`、索引与缓冲 |
| 重复调用 `finish()` | 返回 `Err("stream session already finished")`，不可重用 | 返回 `Err`，不可重用 |
| 报告 `findings` 顺序 | 不承诺与 Full 顺序一致（多重集/分数/计数/守恒严格一致） | 同左 |

- **统一终点（`after_JSON_parse_all_modes`）四对平衡基准（空闲执行，未舍入比值判门槛，详见 [`docs/bench-a9761f8-summary.json`](bench-a9761f8-summary.json)）**：
  - `A (full)`：`1,590.86 ms`（上中位 `1,592.85`），`503,984 KiB`（逐轮 `[503728, 377364, 504240, 504572]`，波动 `127,208 KiB` — 不将单次降幅写成稳定保证）。
  - `B (B1 byte:65536)`：**`1,421.20 ms`（`-10.66%`）**，**`283,482 KiB`（`-43.75%`，波动 `1,244 KiB`）** — **`4/4` 对达标**。
  - `C (B2 b2-stream)`：**`1,657.23 ms`（`+4.17%`）**，**`252,758 KiB`（`-49.85%`，波动 `42,788 KiB`）** — **`4/4` 对达标**。
- **1k / 10k / 50k 规模与重复率资源曲线（预算 `1,536 MiB`，详见 [`docs/scale-curve-summary.json`](scale-curve-summary.json)）**：
  - 50,000 行：`B1` 为 `1,697..1,718 ms / 140.8..142.0 MiB`；`B2` 为 `1,927..1,976 ms / 137.9..138.8 MiB`。`max_findings=2000` 严格限制报告内存，同时保留精确 `p0_count`（5% 重复 `4,995`，20% 重复 `19,980`）。

### 5.5 响应 `review-c434dbf`：纯 MoonBit 发布门禁 API 与规模曲线门禁

- **原生严格发布 API（[`publish.mbt`](../publish.mbt)）**：`audit_publishable_jsonl`、`ProvenanceStreamSession::new_publishable` 与 `B2TwoPassSession::new_publishable` 将字段白名单、Int32 范围、`content`/`extracted_full_text` 互斥、全部解码重复 JSON 键拒绝与标识符隐私校验（零原值回显）直接下沉到纯 MoonBit 层，同时保留原有低层 API 兼容性。
- **规模负载区分**：`light` 曲线每行仅 `1` 个调用（`50k` 行 = `50k` 调用），而 `10k` 四对平衡基准每行 `6` 个调用（`10k` 行 = `60k` 调用），两者**不可直接按行数对比**；同结构 `multi6`（6 调用/行）对比由 `node scripts/bench_scale_curve.mjs --profile multi6 --rows 1000,10000 --dups 0,5 --out _build/bench/scale-multi6.json` 输出。
- **18 点精确门禁**：`--verify` 逐点校验 `total_calls`、`verdict`、`p0_count = d*(2*(N/100)-1)`、`dup_call_p0 = d*((N/100)-1)`、`unverifiable_citations = d*(N/100)`、`citation_conserved`、`findings_returned = min(p0, 2000)` 与 `maxRSS_KiB <= 1,536 MiB`（含最后一块与 `finish()` 后采样）。默认输出至 `_build/bench/scale-curve.json`，不再污染 `docs/`。

### 5.6 剩余已知限制

- 仅验证**调用存在性、可用时间、执行模式与重试恢复链**，不验证语义支持关系或事实真伪。
- `publish.mbt` 已通过 `is_clean_identifier`（单次扫描等价于 `redact_sensitive == s && !has_uncertain_redaction`）与 `parse_provenance_from_json_obj` 消除严格发布入口的二次 `@json.parse` 与二次重复键扫描；低层 `parse_provenance_trajectory_json` 仍保留原有兼容路径。
- 未实现跨轨迹（跨会话）异步回调引用校验。
- Native Windows 运行时因本机未安装 MSVC 仍未本地验证（Linux Native 已由 CI `native-ubuntu` 覆盖）。

### 5.7 响应 `review-264c919`：截断前 `rule_counts`、精确 Oracle、`publishable` vs `compat` 基准与严格契约收口

- **截断前 `rule_counts`（Full / B1 / B2 完全一致）**：`ProvenanceStreamSession` 在 `max_findings` 截断**前**按规则 ID 累计 `rule_counts`（并在回溯撤销时按精确规则 ID 递减），`render_provenance_json` 输出排序后的 `"rule_counts":{...}`。`scripts/bench_scale_curve.mjs` 的 `dup_call_p0` 现分别输出 `{observed_total, returned, truncated, expected}`。
- **精确唯一 ID 与 `dup_call_p0` Oracle 核验（默认写入 `_build/bench/`）**：
  - `light 50k 5%`：`unique_ids_expected = 47,505`（旧公式多 15），`dup_call_p0 = {observed_total: 2495, returned: 998, truncated: 1497, expected: 2495}`。
  - `multi6 10k 5%`：`unique_ids_expected = 59,505`，`dup_call_p0 = {observed_total: 495, returned: 495, truncated: 0, expected: 495}`。
  - `multi6 10k 20%`：`dup_call_p0 = {observed_total: 1980, returned: 654, truncated: 1326, expected: 1980}`（修复截断后误报 `654`）。
- **四对平衡基准：`--api publishable` vs `--api compat`（10,000 行 / 60,000 调用 / 28,370,029 B，空闲实测）**：

| API 口径 | A: `full` (ms / KiB) | B: `B1 byte:65536` | C: `B2 b2-stream` | 逐对达标 (`B1` / `B2`) |
| :--- | :--- | :--- | :--- | :--- |
| **`publishable`（默认推荐）** | `2,035.74` / `507,296` | `1,967.25` (**`-3.36%`**) / `338,140` (**`-33.34%`**) | `2,155.84` (**`+5.90%`**) / `271,250` (**`-46.53%`**) | **`4/4` / `4/4`** |
| `compat`（低层兼容） | `1,486.43` / `505,586` | `1,386.40` (`-6.73%`) / `299,302` (`-40.80%`) | `1,579.40` (`+6.25%`) / `274,688` (`-45.67%`) | `3/4` / `4/4` |

  *(注：`publishable` 因白名单、全部解码重复键与标识符隐私检查，Full 耗时高于 `compat` 约 +37%，但峰值内存几乎持平；`compat` 中 1 对出现 Full RSS 波动至 `377,504 KiB`。)*
- **Stage C 严格输入契约（`publish.mbt` + `trajectlint_validate.mjs`）**：
  - 在浮点解析前按词法精确校验 `turn_index`/`http_status`/`reported_bytes`/`extracted_text_bytes` 为 `[0, 2147483647]` 精确整数（接受 `0`、`1`、`1.0`、`1e0`、`1.50e1`、`2147483647`；拒绝 `1.00000000000000001`、`1.5`、`-1`、`-0`、`2147483648`）；
  - 拒绝冲突的 `id`/`trajectory_id` 与 `reported_bytes`/`extracted_text_bytes`（相等允许）；
  - 拒绝非 `assistant` 轮次携带非空 `citations` 或 `cited_call_ids`（空 `[]` 允许）；
  - 保留 `verified_citations` 按原始引用边计数（如 `["call_1","call_1"]` 计 4 边，不等同去重唯一证据 ID），并在 README 显式说明。

### 5.8 引用边策略、重复键检测前提与配对端隐私分离（响应 `review-e41f511` Stage A）

- **原始引用边 vs 唯一证据 ID 明确策略**：
  - `repeatedReference`（如 `call_ids: ["call_1", "call_1"]`）：按**原始引用边**分别校验与计数，避免静默折叠掩盖重复声明；不等同多份独立证据。
  - `doubleForm`（同一轮同时填写 `citations` 与 `cited_call_ids`）：两者各自的引用边均参与校验与计数（示例中计 `4` 边），下游统计独立证据时应按 `(call_id)` 去重。
  - `sameClaim`（不同轮次复用相同 `claim_id`）：允许跨轮修订或补充引用同一主张，每条边仍须独立满足可用时间约束。
  - `emptyClaim`（`claim_id: ""`）：合法可选元数据，不影响时间与引用目标校验。
- **原始 JSON 重复键检测前提**：`check_no_duplicate_json_keys` 必须在反序列化为 `Map`/`Object` **之前**针对原始 UTF-8/JSON 字节执行（现已覆盖核心库 Full/B1/B2、Moon Trace、配对两端与 OpenHands，且强制剥离可选开头 BOM 与 `128` 层嵌套上限）；已解析的对象在语义上无法还原原始重复键。
- **配对审计（`audit_moon_trace_paired` / `audit_unified.mjs --sidecar`）可发布性分离**：显式分别输出 `source_publishable`、`sidecar_structure_verdict`、`sidecar_privacy_verdict`、`sidecar_publishable` 与 `pairing_verdict`；仅当三侧全部满足时组合 `publishable` 才为 `true`。任何 sidecar 未知扩展字段与重复键一律 `ERR / 2`（零回显），sidecar 敏感值（如 `claim_id` 含邮箱）一律 `HOLD / 1`（零回显）。

---

## 6. 隐私与零回显不变量

1. `cli.mjs` 白名单同步放行可选 `citations`、`cited_call_ids`、`execution_mode`、`delivered_at`、`retry_of`、`parallel_group`，并对全部标识符字符串执行 `redact(v) === v`。
2. 报告 Markdown / JSON 的 `location` 仅使用 1-based 序号（`turn[k].citations[j].call[m]` 等），`trajectory_ref` 使用 `traj#<16-hex FNV-1a>`，**永不回显**原始 `trajectory_id`、`call_id`、`claim_id`、`retry_of` 或 `parallel_group`。
3. 所有 `R00`–`R07` 检查与 `R06-UNCERTAIN-BOUNDARY` 阻断完整保留；`--redact` 模式下非隐私 `P0`（含 `R08-*`）与 `R06-UNCERTAIN-BOUNDARY` 均写入 `blockers` 阻止写出。

---

## 7. 严格模式三态真值判定（回应 `review-84dd55b` #3）

| 状态 | 计入 `verified_citations`？ | 兼容模式 (`strict_provenance: false`) | 严格模式 (`strict_provenance: true`) |
| :--- | :---: | :--- | :--- |
| `Verified` | **是** | 通过 | 通过 |
| `Unverifiable(MissingAnswerCitations)`（回答缺引用） | 否（单独计 `turns_missing_citations`） | 发 `P2Info`，默认可 `GO`，报告显式列出覆盖缺口 | **发 `P0Critical`，强制 `HOLD`（无论总分）** |
| `Unverifiable(reason)`（已有引用但缺时间戳/`delivered_at`/歧义目标） | 否（单独计 `unverifiable_citations`） | 发 `P2Info`，报告与 `turns_missing_citations` 分开列示 | **发 `P0Critical`，强制 `HOLD`（无论总分）** |
| `Failed(rule_id)` | 否（计入 `failed_citations`） | `P0` 直接 `HOLD` / `P1`（stale）扣 7 分 | `P0` 直接 `HOLD` / `P1`（stale）扣 7 分 |

**关键修正**：不再使用仅发 `P1`（可能因总分 `93 >= 85` 仍误放行 `GO`）的方式。严格模式下凡存在必要证据不可核验，一律发射 **`P0Critical`**，数学上保证 `verdict == Hold`。

---

## 8. 优先验收用例（回应 `review-84dd55b` #4）

1. **核心反例（跨轮未来证据）**：Turn 2 回答引用 Turn 4 的 `call_2`；全局 ID 存在、各轮时间合法 → `v0.2.0` 返回 **`GO`**；Phase 2 严格模式返回 **`HOLD`**（`R08-FUTURE-EVIDENCE` @ `turn[2].citations[1].call[1]`）。
2. **核心正对照（合法跨轮引用）**：Turn 4 回答引用 Turn 2 已交付的 `call_1` → 严格模式返回 **`GO`**（`Verified`）。
3. **严格模式缺证据阻断 vs 兼容模式显式区分**：无引用回答、缺 `delivered_at` 的异步调用、歧义重试目标在严格模式下均 **`HOLD`**，在兼容模式下分开统计 `turns_missing_citations` 与 `unverifiable_citations`。
4. **异步交付**：合法异步跨轮引用 `GO`；`delivered_at < finished_at` 报 `R08-INVALID-ASYNC-LIFECYCLE` (`HOLD`)；提前引用未投递结果报 `R08-FUTURE-EVIDENCE` (`HOLD`)。
5. **合法并行**：同轮同 `parallel_group` 重叠调用无 `R01-CALL-OVERLAP` 且双引用 `Verified`。
6. **失败重试链**：显式 `retry_of` 成功恢复引用新调用 `Verified`、引旧调用 `R08-STALE-FAILED-REF`、成环 `R08-RETRY-CYCLE`；同 URL 隐式有序重试；`NegativeEvidence` 引用 404 `Verified`。
7. **时钟偏差边界**：容忍窗口内 `P2Info`，越界 `P0Critical`。
8. **源码兼容**：`integration/consumer/main.mbt` 零修改通过编译与运行。
9. **隐私零回显与不确定性阻断**：报告零回显原始标识符；`R06-UNCERTAIN-BOUNDARY` 在 `provenance` 模式下仍强制 `HOLD`。

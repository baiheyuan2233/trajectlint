# TrajectLint `0.2.0` → `0.3.0` 迁移指南（Release Candidate）

> **发布状态**：当前为候选分支 `release/0.3.0-rc`，**尚未**在 Mooncakes 或 GitHub Releases 正式发布 `0.3.0`。已发布的稳定版仍为 `baiheyuan2233/trajectlint@0.2.0`。

## 1. 向后兼容性总览

- **零破坏性变更（既有 `0.2.0` 公开 API 100% 保持兼容）**：
  - `ToolCall`、`Turn`、`Trajectory`、`AuditConfig`、`AuditReport`、`audit_jsonl`、`audit_trajectories`、`redact_sensitive`
  - `audit_publishable_jsonl`、`ProvenanceStreamSession::new_publishable`、`B2TwoPassSession::new_publishable`
  - `integration/consumer`、`integration/demo_60s`、`examples/registry_smoke_consumer` 无需任何代码改动即可在 `0.3.0` 上编译通过。
- **计划弃用 / 提醒**：
  - `ProvenanceStreamSession::new_with_known_dups`（无快照绑定校验的低层构造器）仍标注弃用，建议迁移至 `ProvenanceStreamSession::new_publishable` 或 `B2TwoPassSession::new_publishable`。

## 2. 新增可选能力（均使用独立入口，不影响默认 `R08` `GO`/`HOLD` 语义）

| 新增 API | 所属文件 | 用途 |
| --- | --- | --- |
| `verify_field_bindings(AnswerFieldCheckInput)` | `field_binding.mbt` | 按必答总数推断（`count_only_inferred`）核验结构化主张—证据字段绑定 |
| `verify_field_bindings_strict(StrictAnswerFieldCheckInput)` | `field_binding.mbt` | 按显式 `required_claim_ids`（`explicit_required_ids`）精确核验完成率与暂缓率 |
| `verify_field_bindings_json(String)` | `field_binding.mbt` | 严格 JSON 入口（拒收重复键、完整 `Int64` 范围、支持可选 `required_claim_ids`） |
| `diagnose_causal` / `minimize_fault` / `compare_policies` / `replay_wait_partial` | `causal_*.mbt` / `minimizer.mbt` / `wait_replay.mbt` | 因果依赖图根因定位、最小复现切片、反事实等待策略模拟 |
| `recorder.mbt` | `recorder.mbt` | 纯 MoonBit 轨迹采集辅助 SDK |

## 3. 字段绑定核心（`field_binding.mbt`）契约要点

1. **原始匿名输入坐标**：
   - `ClaimFieldCheckResult.claim_pos` 按输入出现顺序（优先取 `assertion_pos`）赋值；同时提供 `assertion_pos : Int32?`、`citation_pos : Int32?`、`assertion_positions : Array[Int32]`、`citation_positions : Array[Int32]`，不泄露原始 ID。
2. **重复 `claim_id` 一律丧失 `verified` 资格**：
   - 重复引用或重复断言标记 `MISMATCH`，原因并集按显式 ASCII 字典序排序（顺序无关、同值重复、三项重复均拒绝）。
3. **答错 / 晚到 / 不可核验 与 主动暂缓分离**：
   - `FieldBindingReport` 新增 `answered_claims` 与 `denominator_mode`。
   - `deferred_claims` 与 `abstention_rate_bps` **仅**计入明确未回答的必答项；答错、晚到、重复、不可核验均不计入暂缓。
4. **精确 `Int64` 与原生校验对齐**：
   - 字符串形式 `int` 与定点 `decimal` 完整支持 `[-9223372036854775808, 9223372036854775807]`，零浮点中转；原生入口与 JSON 入口均拒绝负 `scale`、空字段键、负总数与单证据内重复字段键。

## 4. PocketFlow 演示适配层（`snapshot_to_moonbit.py`，仓内示例）

- 解码外层请求与嵌套 JSONL 均采用严格重复键检查（含 `\uXXXX` 转义等价键，任一顺序均拒收；合法单次转义键仍通过），并使用 `parse_float=Decimal` 与 `parse_constant` 拒收非有限数（`NaN` / `Infinity`），有界限制十进制字面量长度 `<= 64`、绝对指数 `<= 30`。
- **精确金额传参建议**：精确金额请使用**十进制字符串**（如 `"89.00"`）；若调用侧已将金额转为 IEEE-754 `float`，丢失的精度无法在适配层恢复。
- 严格校验 `turns`、`citations`、`tool_calls`、`asserted_claims` 元素类型及 `call_ids` 非空字符串（拒绝 `null` / 字符串元素、数字/布尔 ID，零 `str()` / `int()` 强转，零 `AttributeError` 崩溃）。
- 强制受控回答正文与 `asserted_claims` 逐字段对齐及单回答范围，禁止 `has_unparsed_override=false` 清除解析错误。

## 5. 安装与升级路径

- **继续使用已发布稳定版 `0.2.0`**（不含 `verify_field_bindings*`）：
  ```sh
  moon add baiheyuan2233/trajectlint@0.2.0
  ```
- **本地/仓外复验 `0.3.0` 候选包**（尚未上注册表）：
  ```sh
  git clone --branch release/0.3.0-rc https://github.com/baiheyuan2233/trajectlint.git
  cd trajectlint
  node scripts/verify_all_clean_clone.mjs
  ```

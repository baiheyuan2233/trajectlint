# TrajectLint `v0.3.0` 迁移与发布前检查清单（准备稿 · 尚未发布）

> **当前发布状态**：`moon.mod` 仍保持 `version = "0.2.0"`，本轮**不**执行 `moon publish`，**不**覆盖已发布的 Mooncakes `0.2.0`。

## 1. 稳定版 `0.2.0` vs 开发版 `main` API 对照

| 能力 | Mooncakes `0.2.0`（已发布） | `main` 开发分支（预 `0.3.0`） |
| --- | --- | --- |
| `audit_jsonl` / `audit_trajectories` / `redact_sensitive` | 已包含 | 保持兼容 |
| `audit_publishable_jsonl` / `ProvenanceStreamSession::new_publishable` / `B2TwoPassSession::new_publishable` | 已包含 | 保持兼容 |
| `verify_field_bindings`（`count_only_inferred`） | **未包含**（注册表编译报 `Error [4021]`） | 已包含（可选独立入口） |
| `verify_field_bindings_strict`（`explicit_required_ids`） | **未包含** | 已包含（可选独立入口） |
| `verify_field_bindings_json`（支持 `required_claim_ids` 与完整 `Int64` 范围） | **未包含** | 已包含（可选独立入口） |
| `diagnose_causal` / `minimize_fault` / `compare_policies` / `replay_wait_partial` | **未包含** | 已包含（可选独立入口） |

## 2. 语义与契约变更说明（预 `0.3.0`）

1. **原始输入坐标**：
   - `ClaimFieldCheckResult` 保留 `claim_pos`（现按输入出现顺序赋值，优先取 `assertion_pos`），并新增 `assertion_pos : Int32?`、`citation_pos : Int32?`、`assertion_positions : Array[Int32]`、`citation_positions : Array[Int32]`。
   - 不回显原始 `claim_id` / `call_id` / 字段值。
2. **重复 `claim_id` 资格剥夺与顺序无关性**：
   - 重复引用或重复断言不再只写全局错误并放行首项，而是将该主张从 `verified_claims` 剔除，标记 `MISMATCH`，并在其所有出现项上取原因并集后按字典序排序（`[good, bad]` 与 `[bad, good]`、同值重复、三项重复均不可通过）。
   - 多工具调用合并字段规则：仅在同主张引用不同 `call_id` 时合并不同字段键；同一 `call_id` 内的重复字段键或跨 `call_id` 的同键冲突/未知值均拒绝。
3. **答错 / 晚到 / 不可核验 与 主动暂缓分离**：
   - `FieldBindingReport` 新增 `answered_claims : Int32` 与 `denominator_mode : String`（`"explicit_required_ids"` / `"count_only_inferred"` / `"zero_or_invalid"`）。
   - `deferred_claims` 与 `abstention_rate_bps` **仅**统计明确未回答的必答项；答错、晚到、重复、不可核验**不**计入主动暂缓。
   - 仅传总数（`required_claims_total`）无必答 ID 时，采用保守上限防止无关额外主张补足失败/不可核验必答项；需要精确必答追踪请使用 `verify_field_bindings_strict` 或 JSON `required_claim_ids`。
4. **精确 `Int64` 与定点小数**：
   - `Int64` 字符串解析完整覆盖 `[-9223372036854775808, 9223372036854775807]`，无浮点中转；越界一位（`-9223372036854775809` / `9223372036854775808`）拒绝。
   - 原生结构入口与 JSON 入口均拒绝负 `scale`、空字段键、负 `required_claims_total` 及单证据内重复字段键。
5. **计划移除的弃用项**：
   - `ProvenanceStreamSession::new_with_known_dups`（无快照校验构造器，计划 `v0.3.0` 移除）。

## 3. 发布前门禁（待下一轮确认后再执行 `moon publish`）

- [x] `moon check --deny-warn`、`moon fmt` 零差异、`moon test` 三目标全通过
- [x] `verify_field_binding_contract.mjs` JS / WasmGC / Python 三方共享样本逐项对齐 + 5 项阴性对照自检
- [x] `verify_external_pocketflow.mjs` 真实决策快照直通纯 MoonBit（正常 / 互换引用 / 晚到 / 答错 / 暂缓）
- [x] `verify_package.mjs` 归档清单、LF 行尾、仓外独立解包与双打包哈希一致
- [x] `verify_out_of_repo_field_binding_consumer.mjs` 仓外候选包 `js` / `wasm-gc` 通过
- [x] `ubuntu-latest` / `windows-latest` / `macos-latest` / `native` / 6× `cli-bundle` / `release-gate` 全绿
- [ ] 发布前将 `moon.mod` 从 `0.2.0` 升级至 `0.3.0` 并更新 `docs/release-0.3.0.md`
- [ ] 显式授权后执行 `moon publish` 并验证全新独立工程 `moon add baiheyuan2233/trajectlint@0.3.0`

## 4. 诚实边界

- 当前 `independent_third_party_adoption = 0`（仓内与仓外消费者、PocketFlow 接入均为自建验证）。
- `verify_field_bindings*` 仅做确定性结构化字段绑定一致性核验，**不**宣称证明模型内部使用了证据，也**不是**通用自然语言事实核查。

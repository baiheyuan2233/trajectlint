# TrajectLint `v0.3.0` 候选发布与迁移检查清单（尚未发布）

> **当前发布状态**：`moon.mod` 仍保持 `version = "0.2.0"`，本轮**不**执行 `moon publish`，**不**覆盖已发布的 Mooncakes `0.2.0`，**不**修改已提交报名材料。

## 1. 稳定版 `0.2.0` vs 开发版 `main`（候选 `0.3.0`）API 对照

| 能力 | Mooncakes `0.2.0`（已发布） | `main` 开发分支（候选 `0.3.0`） |
| --- | --- | --- |
| `audit_jsonl` / `audit_trajectories` / `redact_sensitive` | 已包含 | 保持兼容 |
| `audit_publishable_jsonl` / `ProvenanceStreamSession::new_publishable` / `B2TwoPassSession::new_publishable` | 已包含 | 保持兼容 |
| `verify_field_bindings`（`count_only_inferred`） | **未包含**（注册表编译报 `Error [4021]`） | 已包含（可选独立入口） |
| `verify_field_bindings_strict`（`explicit_required_ids`） | **未包含** | 已包含（可选独立入口） |
| `verify_field_bindings_json`（支持 `required_claim_ids` 与完整 `Int64` 范围） | **未包含** | 已包含（可选独立入口） |
| `diagnose_causal` / `minimize_fault` / `compare_policies` / `replay_wait_partial` | **未包含** | 已包含（可选独立入口） |
| `integration/external_pocketflow/snapshot_to_moonbit.py` 严格适配层 | 不在库包内（仓内示例脚本） | 已修复正文↔主张四方对齐、必填字段与零浮点截断 |

## 2. 语义与契约变更说明（候选 `0.3.0`）

1. **纯 MoonBit 核心（`field_binding.mbt`）**：
   - `ClaimFieldCheckResult` 保留 `claim_pos`（按输入出现顺序赋值，优先取 `assertion_pos`），新增匿名原始坐标 `assertion_pos`、`citation_pos`、`assertion_positions`、`citation_positions`。
   - 重复引用/重复断言一律剥夺该主张 `verified` 资格并标记 `MISMATCH`，原因并集按显式 ASCII 字典序排序（顺序无关、同值/三项重复均拒绝）。
   - `FieldBindingReport` 新增 `answered_claims` 与 `denominator_mode`；`deferred_claims` 与 `abstention_rate_bps` 仅计入明确未回答的必答项（答错、晚到、重复、不可核验不计入暂缓）。
   - `Int64` 字符串与定点小数完整覆盖 `[-9223372036854775808, 9223372036854775807]`，零浮点中转；原生入口与 JSON 入口均拒绝负 `scale`、空字段键、负总数与单证据内重复字段键。
2. **PocketFlow 演示适配层（`snapshot_to_moonbit.py`）**：
   - 强制单回答范围（多助手轮次须显式传 `assistant_turn_index`，禁止默认取首条）。
   - 保留受控回答子句的实际字段与出现次数，逐主张对齐正文、`asserted_claims`、实际 `citations` 与工具证据；禁止丢弃正文或允许 `has_unparsed_override=false` 清除解析错误。
   - 对三类演示主张（`in_stock` / `sale_price` / `item_offer`）强制必填字段与严格类型（禁止 `int(13.75)` 截断、禁止 `bool` 作编号/数量、`sale_price` 缺 `price_amount` 直接拒绝），保持 `89 == 89.00` 等价。
   - 区分合法无事实暂缓与「有主张无正文」；当正文与主张冲突时，若展示隔离的 `input_assertions_only_verdict`，必须同时展示 `text_derived_moonbit_verdict` 与未通过的整条回答判定（`overall_verified_rate_bps = 0`，绝不显示 100%）。
3. **计划移除的弃用项**：
   - `ProvenanceStreamSession::new_with_known_dups`（无快照校验构造器，计划 `v0.3.0` 移除）。

## 3. 候选发布门禁清单

- [x] `moon check --deny-warn`、`moon fmt` 零差异、`moon test` 三目标（111/111）全通过
- [x] `REVIEW_0f99514/binding.mjs` 11/11（JS === WasmGC）
- [x] `REVIEW_cae495e/adapter.py` 11/11（JS === WasmGC，拒绝只改正文/小数截断/缺必填金额，保持 `89 == 89.00`）
- [x] `scripts/verify_field_binding_contract.mjs` 56/56 三方共享输入差分 + 5 项阴性对照自检
- [x] `scripts/verify_external_pocketflow.mjs` 23/23 原始轨迹端到端用例 + 4 项定向门禁阴性自检
- [x] `scripts/demo_pocketflow_decision_tradeoff.mjs` 离线三步对照（89 -> 仅改正文 137 未通过 -> 工具更新 137 重跑通过）
- [x] `scripts/verify_package.mjs` 仓外独立解包、LF 行尾、零多余文件与双打包哈希一致
- [x] `scripts/verify_out_of_repo_field_binding_consumer.mjs`（保持已发布 `0.2.0` 报 `Error [4021]` 预期对照，仓外候选包 `js`/`wasm-gc` 通过）
- [x] 全部历史回归（`fields.py` 10/10、`answer_probe.py`、`paired_check.py` 保留 P90 偏差、`verify_all_clean_clone.mjs` 69/69）
- [x] 远端 CI 12 项作业全绿
- [ ] 待显式确认发布时：将 `moon.mod` 从 `0.2.0` 升级至 `0.3.0`，撰写正式 `docs/release-0.3.0.md`
- [ ] 执行 `moon publish` 并验证全新独立工程 `moon add baiheyuan2233/trajectlint@0.3.0`

## 4. 诚实边界与剩余限制

- **`independent_third_party_adoption = 0`**：PocketFlow 接入、仓内示例与仓外候选包校验均为维护者自建验证，无独立第三方采用。
- **能力边界**：结构化字段绑定核验与受控演示语法适配**不**证明模型内部实际使用过证据，**不是**通用自然语言事实核查。
- **未测范围**：自由自然语言回答、超出 `Int64` 有效精度的科学计数法/大浮点数值、其余 `Node 20.x` 小版本、macOS 真 Chrome CDP（仅 Ubuntu 与 Windows 跑 `verify_workbench_browser.mjs`）。

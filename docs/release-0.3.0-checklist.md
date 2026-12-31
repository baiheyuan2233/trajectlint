# TrajectLint `v0.3.0` 发布与迁移核对清单（已发布）

> **当前发布状态（2026-12-31）**：`v0.3.0` 已基于提交 `63e13854dc0279b5c8d31ee495701d6e72f6f07e` 正式发布至 [Mooncakes `baiheyuan2233/trajectlint@0.3.0`](https://mooncakes.io/docs/baiheyuan2233/trajectlint)（校验和 `55c77f7bd89090560860812fe30f67bdf6be270490ad4ad8af69c1e7c371f48f`）与 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)。未覆盖历史 Mooncakes `0.2.0` 或 [`docs/release-0.2.0.md`](release-0.2.0.md)，未修改已提交报名材料。正式发行说明见 [`docs/release-0.3.0.md`](release-0.3.0.md)。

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
- [x] `.github/workflows/stable_check.yml` 消除硬编码 `0.2.0`，统一从 `moon.mod` 解析版本并通过 `verify_canonical_cli_artifact.mjs` 精确校验（含 6 项负向故障注入自检）
- [x] `REVIEW_02975f0/boundary.py` 8/8 与 `REVIEW_02975f0/release_check.py` exit `0`
- [x] `REVIEW_046f03d/price_precision.py` 6/6（`precision.diff` + 非有限数/超长/超指数有界拒收）
- [x] `scripts/verify_external_pocketflow.mjs` 39/39 原始轨迹端到端用例 + 11/11 精度与有界拒收回归 + 4 项定向门禁阴性自检
- [x] `docs/release-0.3.0-migration.md` 与 `docs/release-0.3.0-draft.md` 已就绪（8 族 / 17 项策略、精确金额字符串建议、RC 与正式版边界明确）
- [x] 前序基线 `046f03dbbdf4381e3ff9eb43168d51787a449e57`（`release/0.3.0-rc`）Run [`52912032146`](https://github.com/baiheyuan2233/trajectlint/actions/runs/52912032146) 12/12 `success`
- [x] 最终候选提交 `63e13854dc0279b5c8d31ee495701d6e72f6f07e` 在 `release/0.3.0-rc`（Run [`52921332476`](https://github.com/baiheyuan2233/trajectlint/actions/runs/52921332476)）与快进合并后的 `main`（Run [`52931271387`](https://github.com/baiheyuan2233/trajectlint/actions/runs/52931271387)）均完成 12/12 远端 CI，且两轮 Linux canonical CLI 归档字节一致（SHA-256 `9e074d9f6d63a9b78a1e977e4c6952692cf41a582917f0394a3ba6428d0ae83e`）

## 4. 正式发布执行与复验记录（2026-12-31 已完成）

1. [x] 将 `release/0.3.0-rc` 无损快进合并至 `main`（`63e13854dc0279b5c8d31ee495701d6e72f6f07e`），远端 CI Run [`52931271387`](https://github.com/baiheyuan2233/trajectlint/actions/runs/52931271387) 12/12 全绿。
2. [x] 在干净检出（`63e13854dc0279b5c8d31ee495701d6e72f6f07e`）执行 `moon publish` 发布 `baiheyuan2233/trajectlint@0.3.0`（`Server status: 200 OK`，[注册表清单](https://mooncakes.io/api/v0/manifest/baiheyuan2233/trajectlint@0.3.0) `checksum = 55c77f7bd89090560860812fe30f67bdf6be270490ad4ad8af69c1e7c371f48f`）。
3. [x] 在全新无 `moon.work`、无本地路径依赖的独立临时目录执行 `moon add baiheyuan2233/trajectlint@0.3.0`，实测解析版本 `0.3.0`，`field_binding_consumer` 与 `registry_smoke_consumer` 在 **JS 与 WasmGC** 双后端均编译运行通过（`FIELD_BINDING_CONSUMER_OK`、`REGISTRY_SMOKE_CONSUMER_OK GO,HOLD,ERR`）。
4. [x] 创建 `v0.3.0` 附注标签（永久锁定于 `63e13854dc0279b5c8d31ee495701d6e72f6f07e`）及 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)，上传 Linux CI canonical CLI 归档 `trajectlint-cli-0.3.0.zip` 与 `trajectlint-cli-0.3.0.files.json`，并从公开 URL 重新下载复验 SHA-256 与 12 文件清单全通过。

## 5. 诚实边界与剩余限制

- **`independent_third_party_adoption = 0`**：PocketFlow 接入、仓内示例与仓外候选包校验均为维护者自建验证，无独立第三方采用。
- **能力边界**：结构化字段绑定核验与受控演示语法适配**不**证明模型内部实际使用过证据，**不是**通用自然语言事实核查。
- **未测范围**：自由自然语言回答、超出 `Int64` 有效精度的科学计数法/大浮点数值、其余 `Node 20.x` 小版本、macOS 真 Chrome CDP（仅 Ubuntu 与 Windows 跑 `verify_workbench_browser.mjs`）。

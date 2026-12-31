# TrajectLint `v0.3.0` 发行说明草稿（已归档）

> **状态更新（2026-12-31）**：`v0.3.0` 已基于提交 `63e13854dc0279b5c8d31ee495701d6e72f6f07e` 正式发布至 [Mooncakes `0.3.0`](https://mooncakes.io/docs/baiheyuan2233/trajectlint) 与 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)。请查阅正式发行说明：[docs/release-0.3.0.md](release-0.3.0.md)。本草稿保留作发布前历史记录。

## 概述

`TrajectLint v0.3.0` 在保持 `0.2.0` 全部既有公开 API 与默认 `R08` 审计语义兼容的基础上，新增了可选的纯 MoonBit 结构化字段绑定核验核心、因果依赖图与根因诊断、最小故障复现引擎、反事实等待策略模拟、离线 WasmGC 五页工作台，以及统一版本号 CI 发行校验管线。

## 核心更新

1. **纯 MoonBit 结构化字段绑定核验核心（`field_binding.mbt`）**
   - 新增 `verify_field_bindings`、`verify_field_bindings_strict`、`verify_field_bindings_json`（及可选 JS/WasmGC 桥导出）。
   - 提供原始匿名输入坐标（`assertion_pos` / `citation_pos` / `assertion_positions` / `citation_positions`）、重复 `claim_id` 剥夺 `verified` 资格与顺序无关性、答错/晚到与主动暂缓严格分离，以及完整 signed `Int64` 范围（零浮点中转）。
   - 独立三方共享输入差分校验（JS === WasmGC 零宿主导入 === 独立 Python 参考实现）：**56/56** 一致 + **5/5** 阴性对照自检。
2. **因果诊断、最小复现、策略对照与离线工作台**
   - `causal_graph.mbt` / `causal_analysis.mbt` / `root_cause.mbt`：区分 `Explicit` / `Inferred` 边，按 `ProvableViolation` / `CandidateRootCause` / `InsufficientEvidence` 三类认识论输出零回显根因诊断。
   - `dependency_slice.mbt` / `minimizer.mbt`：反向依赖切片 + 确定性 `ddmin`。
   - `wait_replay.mbt`：**8 族（17 项）**等待与重试策略对照与 Pareto 前沿，严格区分 **1 族观察基线**（`immediate_answer`，`observed`）、**6 族反事实等待/暂缓策略**（`wait_first_delivery`、`fixed_wait`、`wait_all_required`、`percentile_budget` P90/P95、`abstain_on_timeout`、`delay_claim_on_partial`，`counterfactual_estimate`）与 **1 族需重跑验证的超时重试策略**（`timeout_then_retry`，`unverifiable_requires_rerun`）。
   - `scripts/build_lab.mjs`：五页离线 WasmGC 工作台（严格 `connect-src 'none'` CSP）。
3. **PocketFlow 演示适配层严格化（仓内维护者插桩示例）**
   - 严格 JSON 重复键（含 `\uXXXX` 转义等价键）、十进制精确解析（`parse_float=Decimal` + `parse_constant` 拒收 `NaN`/`Infinity` + 有界长度 `<= 64` 与指数 `|exp| <= 30`；避免 `89.0000000000000001` / `88.9999999999999999` 被浮点舍入为 `89`）与嵌套数组/字段类型校验，消除 `str()` / `int()` 强转与空元素崩溃。
   - **金额精度建议**：调用方传入精确金额时应优先使用**十进制字符串**（如 `"89.00"`）；若调用方已先经 IEEE-754 `float` 舍入，适配层无法恢复已丢失精度。
   - 受控回答正文、`asserted_claims`、实际 `citations` 与工具证据四方对齐；离线三步对照演示（正常 `89` → 仅改正文 `137` 整条未通过 `0` bps → 工具更新 `137` 重跑通过）。
   - 39 项原始轨迹端到端用例 + 11 项精度与有界拒收回归 + 4 项定向阴性门禁自检全部纳入 CI。
4. **CI 单一版本来源与严格产物校验**
   - `.github/workflows/stable_check.yml` 仅从根 `moon.mod` 解析一次版本号并通过 job output 传递给全部 6 个矩阵作业；新增 `scripts/verify_canonical_cli_artifact.mjs` 精确校验文件名、SHA-256、文件数、清单版本与冒烟运行（含 6 项负向故障注入自检）。
   - 修正 `cmd/main/main.mbt` 与 `scripts/demo_live_async_producer.mjs` 运行时版本输出。

## 稳定版与候选版安装对照

- **已发布稳定版（Mooncakes `0.2.0`）**：`moon add baiheyuan2233/trajectlint@0.2.0`（**不含** `verify_field_bindings*`；用 `0.2.0` 缓存编译新示例按预期报 `Error [4021]`）。
- **候选版（`release/0.3.0-rc`，未上注册表）**：从候选分支构建并运行 `node scripts/verify_all_clean_clone.mjs`、`node scripts/verify_package.mjs`、`node scripts/verify_out_of_repo_field_binding_consumer.mjs`。

## 诚实边界与未验证范围

- **`independent_third_party_adoption: 0`**：PocketFlow 接入、仓内消费者及仓外候选包验证均为维护者自建验证。
- **能力边界**：结构化字段绑定核验与受控演示语法适配**不**证明大模型内部使用了证据，也**不是**通用自然语言事实核查。
- **尚未验证**：`0.3.0` 注册表直接安装（`moon add baiheyuan2233/trajectlint@0.3.0` 须待正式发布后验证）、macOS 真 Chrome CDP（仅 Ubuntu/Windows）、其余未测 `Node 20.x` 小版本、超出 `Int64` 有效精度的科学计数法数值。
- **详情见**：[0.2.0 → 0.3.0 迁移指南](release-0.3.0-migration.md) 与 [0.3.0 候选发布清单](release-0.3.0-checklist.md)。

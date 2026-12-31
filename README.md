# TrajectLint (`v0.3.0` · 历史稳定版 `v0.2.0`)

**Agent 轨迹因果完整性与隐私审计引擎**  
**Pure MoonBit Agent Trajectory Causal Integrity & Privacy Audit Engine**

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![Language: MoonBit](https://img.shields.io/badge/Language-MoonBit-purple.svg)](https://www.moonbitlang.com/)
[![Stable: 0.3.0](https://img.shields.io/badge/Stable-0.3.0-green.svg)](https://mooncakes.io/docs/baiheyuan2233/trajectlint)
[![GitHub Release: v0.3.0](https://img.shields.io/badge/Release-v0.3.0-blue.svg)](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)
**[安装 v0.3.0（Mooncakes）](https://mooncakes.io/docs/baiheyuan2233/trajectlint)** · **[下载独立 CLI（GitHub Release v0.3.0）](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)** · [发布源码（`v0.3.0`）](https://github.com/baiheyuan2233/trajectlint/tree/63e13854dc0279b5c8d31ee495701d6e72f6f07e) · [v0.3.0 正式发行说明](docs/release-0.3.0.md) · [0.2.0 → 0.3.0 迁移指南](docs/release-0.3.0-migration.md) · [历史 v0.2.0 发布与复验](docs/release-0.2.0.md)

**工具已完成，助手就一定收到了结果吗？收到了就一定真正用了吗？**  
请严格区分三个层次：
1. **已交付（Delivered）**：异步工具的结果已在回答时刻前抵达消费端（`delivered_at <= answer_at`）。
2. **已引用（Cited）**：助手在轨迹中显式声明了引用该 `call_id` 的主张（TrajectLint `--provenance-strict` 严格审计校验 **Delivered + Cited**，即 `R08`；单独脱敏不执行 `R08`）。
3. **已使用（Used）**：回答正文与显式引用确实和决策时刻冻结的证据快照字段一致，而非静态模板、前缀误配或跨商品错拼。TrajectLint 默认审计（`R08`）**不猜测自然语言事实**；`v0.3.0` 正式版提供独立可选的纯 MoonBit 核心入口 `verify_field_bindings` / `verify_field_bindings_strict` / `verify_field_bindings_json`（`field_binding.mbt`，保持既有接口与默认 `GO`/`HOLD` 语义不变），并在仓外开源框架接入示例 [PocketFlow 决策快照演示](integration/external_pocketflow/README.md) 中提供离线三步对照（正常 `89` → 仅改正文为 `137` 时时序 `GO` 但整条回答核验 `MISMATCH` 且通过率为 `0` → 工具真实更新为 `137` 重跑后 `VERIFIED`，另附未知库存暂缓与晚到对照，`independent_third_party_adoption = 0`）。
   - 注意：`Used` 在本项目中**严格限定**为受控结构化字段一致性与输入干预试验，**不能证明模型内部实际使用过证据**，也不构成通用自然语言事实核查。

### 稳定版（Mooncakes `0.3.0`）与历史稳定版（Mooncakes `0.2.0`）对照

| 版本 / 来源 | 包含的公开 API | 安装与一键复验 | 备注 |
| :--- | :--- | :--- | :--- |
| **当前稳定版：Mooncakes `0.3.0`**（2026-12-31 正式发布） | 全部 `0.2.0` 稳定 API + 可选 `verify_field_bindings` / `verify_field_bindings_strict` / `verify_field_bindings_json` + `diagnose_causal` / `minimize_fault` / `compare_policies` / `replay_wait_partial` | `moon update && moon add baiheyuan2233/trajectlint@0.3.0`（独立 CLI 见 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)） | 已在全新无 `moon.work` 临时工程验证 `js` 与 `wasm-gc` 双端安装运行；详见 [v0.3.0 正式发行说明](docs/release-0.3.0.md)、[迁移指南](docs/release-0.3.0-migration.md) 与 [发布清单](docs/release-0.3.0-checklist.md) |
| **历史稳定版：Mooncakes `0.2.0`**（2026-12-30 发布，保留未覆盖） | `audit_jsonl`、`audit_trajectories`、`redact_sensitive`、`audit_publishable_jsonl`、`ProvenanceStreamSession::new_publishable`、`B2TwoPassSession::new_publishable` | `moon add baiheyuan2233/trajectlint@0.2.0`（见 [最小稳定版示例](examples/registry_smoke_consumer/main.mbt) 与 [v0.2.0 复验](docs/release-0.2.0.md)） | **不包含** `verify_field_bindings*`；用 `0.2.0` 编译字段绑定消费者按预期报 `Error [4021]` 缺新符号 |

```sh
node scripts/demo_pocketflow_decision_tradeoff.mjs
node scripts/verify_field_binding_contract.mjs
node scripts/verify_external_pocketflow.mjs
```


TrajectLint 是一个纯 MoonBit（核心库零外部依赖）实现的 **Agent 轨迹发布前审计引擎**。面向把工具调用日志整理为评测集、回放集或故障样本的开发者，通过一次 `audit_jsonl` 或 `audit_trajectories` 调用，发现单看每条记录似乎正常、合在一起却矛盾的 **时间因果冲突、调用引用断链、失败未恢复与隐私残留**。

## 仓库新增 · 如果允许多等 500 毫秒，值得吗？

在[最新通过的 CI](https://github.com/baiheyuan2233/trajectlint/actions/workflows/stable_check.yml) 下载 `trajectlint-replay`，解压后打开 TrajectLint.html，点击「等待模拟」。也可按下节两条命令本地构建。六条合成轨迹中，500 毫秒预算将迟交引用从 5 条降至 2 条；10 秒可以清零，但仍有一条邮箱阻止整批发布。支持导入自己的小批量轨迹。在解压目录运行 `node experiment.mjs`，用 96 条合成订单比较模拟结果与本机真实超时开销。详见[模型、复验与限制](docs/wait-replay.md)。

![等待预算对照，10 秒档迟交清零但隐私风险仍然阻止发布](docs/wait-replay.png)

本功能只在仓库开发版提供，未包含在 Mooncakes 0.2.0 或上方发布时的归档里。模拟固定其他事件，用已知的未来交付时间做事后分析，不改变输入、原始裁决或 CI 放行条件。

## v0.3.0 正式新增 · Agent 故障诊断、最小复现与反事实策略引擎

> **发布口径**：`v0.3.0` 已于 2026-12-31 正式发布至 [Mooncakes `0.3.0`](https://mooncakes.io/docs/baiheyuan2233/trajectlint) 与 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)（标签锁定于 `63e13854dc0279b5c8d31ee495701d6e72f6f07e`）；历史 Mooncakes `0.2.0` 保持未改动。下列能力已在纯 MoonBit 核心与离线 WasmGC 工作台中实现并验证。

1. **因果依赖图与根因定位**（`causal_graph.mbt` / `causal_analysis.mbt` / `root_cause.mbt`）：将用户输入、助手回答、工具启动/完成/交付、引用、重试建模为有向图，区分 `Explicit` 与 `Inferred`（纯时间顺序绝不当作因果）；提供非递归 `O(V+E)` Kahn 拓扑排序、迭代 Tarjan SCC 环检测、反向 BFS 与 DAG 关键路径，并按 `ProvableViolation` / `CandidateRootCause` / `InsufficientEvidence` 三类认识论输出零原值回显诊断。
2. **最小故障复现引擎**（`dependency_slice.mbt` / `minimizer.mbt`）：结合行隔离、反向依赖切片（含 `retry_of` 与最早用户锚点闭包）、确定性种子 `ddmin` 和 FNV-1a 结果缓存，严格校验重审后的 Schema、逻辑引用绑定与零新增合成错误；默认仅输出诊断 JSON，`--write-repro` 会先独立脱敏并重审（拒绝导出 `R06-*`/`R07-*` 或残留隐私风险）。10,003 调用合成重试超时样本实测缩减至 2 调用（`99.98%`）。明确标注局部最小 / 依赖切片，不宣称全局最优。
3. **8 族（17 项）等待与重试策略对照与 Pareto 前沿**（`wait_replay.mbt`）：严格区分 **1 族观察基线**（`immediate_answer`，`observed`）、**6 族反事实等待/暂缓策略**（`wait_first_delivery`、`fixed_wait`、`wait_all_required`、`percentile_budget` P90/P95、`abstain_on_timeout`、`delay_claim_on_partial`，`counterfactual_estimate`）与 **1 族需重跑验证的超时重试策略**（`timeout_then_retry`，`unverifiable_requires_rerun`，绝不用模拟 `GO` 覆盖真实 `HOLD`），输出精确整数最近秩 `P50/P95/P99` 与可验证 Pareto 前沿。
4. **五页离线 WasmGC 故障诊断工作台**（`scripts/build_lab.mjs`）：`Overview` / `Timeline` / `Causal Graph` / `Minimal Reproducer` / `Policy Lab`，严格 `connect-src 'none'` CSP、零 WasmGC 宿主导入、大图聚合分页、脱敏报告导出。
5. **纯 MoonBit 轨迹采集 SDK**（`recorder.mbt`）：记录 `trace_id`、`call_id`、`parent_call_id`、`started_at`、`finished_at`、`delivered_at`、`answer_at`、`citation_ids`、`retry_of`；缺失交付时间或引用时绝不伪造字段，直接产出 `HOLD` / `InsufficientEvidence`。

详见 [v0.3 架构、复杂度、生态调研与局限说明](docs/v0.3-architecture.md)。所有自建消费与演示工程均明确标注，**不虚构独立第三方采用（`independent_third_party_adoption = 0`）**。

```sh
node cli.mjs --diagnose examples/future_evidence.jsonl
node cli.mjs --minimize --target-rule R08-FUTURE-EVIDENCE examples/future_evidence.jsonl
node cli.mjs --compare-policies examples/future_evidence.jsonl
```

## 先试一次 · 不联网的证据时间线

**想看现场计时？** 从包含此功能的 [Actions 构建](https://github.com/baiheyuan2233/trajectlint/actions) 下载 `trajectlint-replay`，解压后运行 `node live.mjs`。两次回答相同，分别在收到价格之前和之后报出 89 元。将生成的两份 JSONL 拖入同包网页复核，或用 Node 22 / 24 运行 `node verify.mjs` 比较 12 组输入的批量、流式和 WasmGC 结果。详见[实验说明](scripts/replay/README.md)。本地按 CI 构建网页和独立 CLI 后，执行 `python scripts/build_replay.py`，输出在 `_build/replay/`。

在 GitHub Actions 成功的构建中下载 `trajectlint-offline-lab` 并解压，或在仓库根目录执行以下命令。

```sh
moon build --target wasm-gc --release
node scripts/build_lab.mjs
```

直接打开 `_build/lab/TrajectLint.html`。第 6 秒助手已经报价，第 8 秒价格才交付。将交付时间移到第 5 秒，再比较两种审计结果。还可以试试引用缺失、邮箱残留，或下载合成 JSONL 交给 CLI 复核。示例只改输入，所有裁决均来自编译后的 MoonBit 核心。

「本地文件」只接受 TrajectLint UTF-8 JSONL，严格模式在独立 Worker 内分块读取，最大 16 MiB、每行 256 KiB、超时 30 秒。浏览器需支持 WasmGC 和本地 Blob Worker。页面无网络请求、无持久化，不负责脱敏写出。界面最多显示 50 项，下载的报告也受核心返回上限约束。供本地诊断使用，分发数据前仍需核对范围。页面本身由项目脚本生成，不在 Mooncakes 库包内。

### 为什么要保留毫秒以下的时间？

当记录显示回答在 `06.000000000Z` 生成、引用的结果在 `06.000000001Z` 交付时，直接转成毫秒会将二者判为同时发生。页面上点击「与回答同时」和「晚 1 纳秒」可以复核这个边界。[实验方法与限制](docs/delivery-pairs.md)

## 命令行对照

> **重要口径提示**：基础 `node cli.mjs`（不带 `--provenance-strict`）**仅运行 `R00`–`R07` 隐私与轨迹级检查，不启用回答级因果证据追溯**，因此对跨轮未来证据会返回 `0 / GO`。**发布门禁请务必使用 `--provenance-strict` 或 `scripts/audit_unified.mjs`**。

从 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0) 下载经过 CI 矩阵验证的独立 CLI 发行包 `trajectlint-cli-0.3.0.zip` 与配套清单 `trajectlint-cli-0.3.0.files.json`（与 Mooncakes 纯库归档分离，内置 `.mjs` ESM 桥、`"type": "module"` `package.json`、共享验证器 `trajectlint_validate.mjs` 及最小示例 `examples/*.jsonl`，已在 `commonjs` / `module` / 无 `package.json` 父目录中实测通过；历史 `0.2.0` 文档见 `docs/release-0.2.0.md`），解压后进入该目录，将下列命令中的 `scripts/audit_unified.mjs` 替换为 `audit_unified.mjs`。以下命令按源码仓库路径展示，需先构建核心和适配器 JS 桥。

```sh
# 1. [推荐发布门禁] 严格回答级证据追溯 -> 退出码 1 (HOLD, R08-FUTURE-EVIDENCE)
node cli.mjs --provenance-strict examples/future_evidence.jsonl

# 2. [推荐统一入口] 自动格式路由严格审计 -> 退出码 1 (HOLD, R08-FUTURE-EVIDENCE)
node scripts/audit_unified.mjs --format trajectlint examples/future_evidence.jsonl

# 3. [基础入口对照] 未启用严格证据追溯 -> 退出码 0 (GO，不拦跨轮未来证据)
node cli.mjs examples/future_evidence.jsonl

# 4. [修复后对照] 早到证据 -> 退出码 0 (GO)
node cli.mjs --provenance-strict --stream examples/future_evidence_fixed.jsonl

# 5. [结构拒收对照] 同一对象重复 call_ids (stdin) -> 退出码 2 (stderr 结构化 JSON，无回显)
echo '{"id":"t","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"a","citations":[{"claim_id":"c","call_ids":["a"],"call_ids":["b"],"role":"supporting"}]}]}' | node audit_unified.mjs --format trajectlint -
```

### API 错误处理与发布契约速查

| 场景 | 返回 / 退出码 | 处理建议与契约说明 |
| :--- | :--- | :--- |
| 通过严格审计 | `Ok(Go)` / `0` | 仅针对被扫描数据；`written: true` 仅在 `--redact` 且最终 `GO` 时发生 |
| 隐私命中 / 不确定边界 / 因果违规 / 严格模式不可核验 | `Ok(Hold)` / `1` | 绝不写出脱敏输出文件；查看 `findings` 与 `provenance` 字段定位（零原值回显） |
| 未知字段 / 脏标识符 / 同对象重复键 / 快照篡改 / 非法精确整数 | `Err` / `2` | 拒绝处理且 stderr 零原值回显；`--redact` 绝不落盘 |
| 大批告警截断 | `truncated_findings > 0` | `findings` 默认上限 `2000` 条，**但 `rule_counts` 在截断前累计**（如 `R02-DUP-CALL-ID` 的 `observed_total` 仍精确） |
| 流式异常中止 / 16 MiB 单行上限 | `abort()` / `Err` | 单行超过 `16 MiB` 立即拒收；中止或 B2 快照不一致时禁止返回统计 |
| 回答级追溯不适用 | `not_applicable: true` | 如 `OpenHands/openhands-feedback` 缺时区/引用/投递字段时显式标为 `unavailable` / `not_applicable` |
| 精确词法整数与别名一致性 | `Err` / `2` | `turn_index` / `http_status` / `reported_bytes` / `extracted_text_bytes` 在浮点解析前按词法校验非负 `Int32`（`0..2147483647`）：允许 `0`、`1`、`1.0`、`1e0`，拒绝 `1.00000000000000001`、`1.5`、`-1`、`-0`、`2147483648`；同时存在且不相等的 `id`/`trajectory_id` 或 `reported_bytes`/`extracted_text_bytes` 一律拒收（相等允许）；非 `assistant` 轮次禁止出现非空 `citations` 或 `cited_call_ids`（空 `[]` 允许） |
| 原始引用边 vs 唯一证据 ID | `verified_citations` | `verified_citations` 按**原始引用边**计数（如 `["call_1","call_1"]` 或同时填写 `citations` 与 `cited_call_ids` 会各自计边），**不等同于去重后的唯一证据 ID 数** |
| 失败重试 | `retry_of` | 显式 `retry_of` 须同目标 URL、同工具且按时间有序交付；未交付或晚于回答均不构成有效恢复 |

- **重复键覆盖边界**（不笼统宣称全格式统一；检测前提为**反序列化前的原始 JSON 文本**）：
  - `trajectlint`（Full / B1 / B2 / `cli.mjs` / `audit_unified.mjs`）：在折叠前拒绝同一 JSON 对象内**全部**解码后重复键（含 `\uXXXX` 转义等价键、BOM 剥离、128 层嵌套上限；字符串值内嵌 JSON 与跨对象同名键合法）。
  - `moon_trace` / `moon_trace_paired`：独立入口保留 `MT-DUP-SPAN-KEY`（`spans` 内）并在其他重复键/超深嵌套时预解析拒收（退出码 `2`）；配对入口对 trace 与 sidecar 双端执行全键检测 + sidecar 严格字段白名单（退出码 `2`）+ sidecar 隐私扫描（退出码 `1`，分离输出 `source_publishable` / `sidecar_publishable` / `pairing_verdict`）。
  - `openhands`：预解析隔离重复键行（`dup_key_rows`、`incomplete: true`、`privacy_verdict != "GO"`）；`audit_unified.mjs` 遇 `dup_key_rows > 0` 退出码 `2`。
  - `OTLP`：经 `JSON.parse` 投影，不声明预解析重复键拦截。
- **事实与证据索引**：关键数字与原始产物绑定见 [`docs/evidence-index.md`](docs/evidence-index.md)（生成：`node scripts/generate_evidence_index.mjs`，校验：`node scripts/verify_evidence_index.mjs`）；真实执行重叠双工具异步演示：`node scripts/demo_live_async_producer.mjs`（纯 MoonBit 审计引擎 + JS Promise 启动屏障调度，两工具均启动后才完成，仓外中文空格目录运行，自建集成，`independent_third_party_adoption: 0`）。
### MoonBit 核心库严格发布入口与低层 API 边界

直接安装 MoonBit 核心库时，**默认推荐调用严格发布入口**（与 `cli.mjs` / `audit_unified.mjs` 1:1 对齐：拒绝未知字段、脏标识符、非整数/越界 Int32 与同对象全部重复 JSON 键，返回 `Err` 且零原值回显）：

| 场景 | 推荐严格发布 API（发布门禁） | 低层兼容 API（**不拒绝**未知字段/脏标识符） |
| :--- | :--- | :--- |
| 全量 JSONL | `audit_publishable_jsonl(jsonl)` | `audit_provenance_jsonl(jsonl, config~)` / `audit_jsonl(jsonl)` |
| 单遍流式（默认，适合 stdin） | `ProvenanceStreamSession::new_publishable()` | `ProvenanceStreamSession::new(...)` |
| 两遍流式（可重读，快照绑定） | `B2TwoPassSession::new_publishable()` | `B2TwoPassSession::new(...)` |
| 已弃用低层构造器 | — | `ProvenanceStreamSession::new_with_known_dups`（无快照校验，计划 `v0.3.0` 移除） |

- **运行环境与诚实边界**：声明 `Node.js >= 20`；CI 已配置 `ubuntu-latest` / `windows-latest` × **`20.19.5` / `22.22.2` / `24.22.2`** 精确补丁版本发行包验证矩阵（不暗示未测的其余 20.x 小版本全部覆盖）。`manifest.json` 仅为本地完整性自检表，不构成密码学签名。`GO` 仅针对被扫描数据；公开数据集 `OpenHands/openhands-feedback` 因缺时区/引用/投递字段，回答级追溯显式为 `unavailable`。
- **失败退出码**：`0` = 最终 `GO`，`1` = `HOLD`（含隐私、因果、不确定边界及严格模式不可核验），`2` = 参数/输入结构/脏标识符/同对象重复键/快照篡改/IO 错误（独立发行包缺桥或坏桥绝不回退仓库 `_build/`）。
- **外部采用边界**：`integration/consumer`、`integration/demo_60s`、`examples/consumer_ci` 与 `scripts/verify_standalone_mbt_consumer.mjs` 均为**自建消费验证**；当前独立第三方维护者采用数为 **`0`**。

---

## 状态总览：已实现 vs 规划中

| 状态 | 能力范围 | 说明 |
| :--- | :--- | :--- |
| **已实现并已验证 (`v0.2.0`)** | `R00`–`R07` 轨迹级因果、引用、结构、状态恢复审计 | RFC 3339 时间戳解析、`user <= started_at <= finished_at <= assistant`、全局唯一 `call_id`、轨迹级 `referenced_call_ids` 存在性校验、同 URL 有序重试恢复 |
| **已实现并已验证 (`v0.2.0`)** | 统一结构化隐私扫描、脱敏与不确定边界阻断 | 递归 RFC 8259 JSON 值解析（含 `\uXXXX` 键名解码、数字/混合数组/嵌套对象）、完整占位符精确匹配、敏感键短值保护、Header/Query/PEM/Bearer、全盘符及 POSIX 路径、IPv4/Email（**默认仅豁免 RFC 2606 示例域名 `example.com`/`example.org`/`example.net`；真实组织域名如 `ietf.org`/`w3.org` 默认拦截并脱敏，仅显式传参豁免**）、截断/未闭合容器保守 `HOLD` |
| **已实现并已验证 (`v0.2.0`)** | JS Bridge、Node CLI、OTLP 单 span 投影与外部回归 CI | 仅在最终 `GO` 时以 `wx`/`0o600` 写出新文件；CI 显式构建 JS 桥并运行 `node scripts/verify_external.mjs`（**13/13**）、`node scripts/verify_package.mjs`（归档内容断言 + 独立解压测试）与 `native-ubuntu` 任务 |
| **已实现并已验证 (`v0.2.0`)** | 三库联合消费与真实三库 60 秒对照演示 ([`integration/`](integration/README.md)) | 通过本地 `integration/moon.work` 运行 `integration/consumer`（5 条对照场景）及 `integration/demo_60s`（真实调用 `moon_scrub@0.5.2` + `mooneval@0.2.2` + `trajectlint@0.2.0` 完整 5 拍对照） |
| **已实现并已验证 (`Phase 2`)** | **Answer-level Evidence Provenance（回答级证据追溯）** | 纯 MoonBit [`provenance.mbt`](provenance.mbt) + `cli.mjs --provenance` / `--provenance-strict`：拦截跨轮未来证据引用（`R08-FUTURE-EVIDENCE`）、统一交付时间校验（违规引用不计入 `verified_citations`）、合法并行（`parallel_group`）、显式 `retry_of` 恢复/错序/跨目标/环检测、时钟偏差容忍及严格模式 `P0` 三态阻断；旧 `v0.2.0` 核心 API 保持不变（`integration/consumer/main.mbt` 零改动通过），Phase 2 增量 API 迁移说明见下文 |
| **已实现并已验证 (`离线适配器`)** | **Moon Trace 离线适配器与冻结评测管线** ([`integration/moon_trace/`](integration/moon_trace/README.md)) | 面向 `guo-dong-123/moon-trace@0.1.3`（MIT）导出格式（Group A：32 条合成输入轨迹 / 64 个 Span，SHA256 已锁定）的纯 MoonBit 只读解析、作用域 ID 投影、结构/时序/隐私审计及显式 sidecar 对照；`scripts/eval_pipeline.mjs` 严格分离 **A/B/C/D** 四组（该 Moon Trace 测试批次 C=0、D=0，OpenHands 公开样本另计） |
| **已发布（当前稳定版）** | [Mooncakes v0.3.0](https://mooncakes.io/docs/baiheyuan2233/trajectlint) · [GitHub Release v0.3.0](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0) | 2026-12-31 发布（提交 `63e13854dc0279b5c8d31ee495701d6e72f6f07e`）。全新无 `moon.work` 临时工程实测 `moon add baiheyuan2233/trajectlint@0.3.0`，JS 与 WasmGC 双端通过新增字段绑定 API 与既有 `0.2.0` 冒烟消费。详见[正式发行说明](docs/release-0.3.0.md)。 |
| **已发布（历史稳定版）** | [Mooncakes v0.2.0](https://mooncakes.io/api/v0/manifest/baiheyuan2233/trajectlint@0.2.0) | 2026-12-30 发布，完整保留未覆盖。详见[历史版本与重现实验](docs/release-0.2.0.md)。 |

---

## 安装与消费（区分 MoonBit 库与 Node CLI）

在已有 MoonBit 工程中执行 `moon update && moon add baiheyuan2233/trajectlint@0.3.0`（如需历史版本 `0.2.0`，仍可安装 `baiheyuan2233/trajectlint@0.2.0`）。参考[字段绑定消费示例](integration/field_binding_consumer/main.mbt)、[最小稳定版示例](examples/registry_smoke_consumer/main.mbt)与[正式发行说明](docs/release-0.3.0.md)。独立离线 CLI 请直接从 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0) 下载 `trajectlint-cli-0.3.0.zip`。

- **MoonBit 核心库（本地 workspace 开发方式）**：参考 [`integration/moon.work`](integration/moon.work) 与 [`integration/consumer/`](integration/consumer/main.mbt)。发布归档通过 [`.moonignore`](.moonignore) 排除了 `integration/`、`review/`、`scripts/`、`docs/` 等开发目录，确保安装包自身不携带嵌套模块或本地工作区依赖。
- **Node CLI（从仓库检出目录运行）**：`cli.mjs` 不在 Mooncakes 归档内；发布归档 **包含** `cmd/bridge` 与 `cmd/main` 源码文件，排除了 `cli.mjs`、`cli.test.mjs`、`evaluate.mjs`、`integration/`、`review/`、`scripts/`、`docs/`、`AGENTS.md`、`HACKATHON.md` 等开发文件（由 `node scripts/verify_package.mjs` 自动断言并在独立解压目录验证）。在仓库根目录运行 `moon build --target js` 后通过 `node cli.mjs ...` 使用。
- **邮件默认豁免策略迁移（P0 修复）**：
  - `find_email_leaks` 与 `redact_sensitive` 默认**仅豁免 RFC 2606 保留示例域名**（`example.com`、`example.org`、`example.net`）。真实组织域名（如 `ietf.org`、`w3.org`）及其子域名在默认模式下均被拦截并脱敏，不再默认原样落盘。
  - 若业务确需放行特定组织域名，请显式传入 `allowed_domains~`（如 `redact_sensitive(txt, allowed_domains=["example.org", "ietf.org"])`）；非邮箱的组织 URL（如 `https://ietf.org/rfc/rfc9110.txt`）不受影响。
  - 内置 `evaluate.mjs` 中原先作为阴性的 4 条真实组织域名邮箱已迁移为阳性断言，并新增组织 URL 作为阴性对照。
- **兼容性与迁移说明**：
  - `v0.2.0` 核心 API（`ToolCall`、`Turn`、`Trajectory`、`AuditConfig`、`AuditReport`、`audit_jsonl`、`audit_trajectories`、`redact_sensitive`）保持不变，`integration/consumer/main.mbt` 无需改动即可编译运行。
  - Phase 2 直接调用方（`e77b927 -> 28dfc2e+`）存在三处新增枚举/字段变更，旧代码对 `CallExecutionMode` 做穷尽匹配或构造 `AnswerProvenanceSummary` 字面量时会触发编译错误（已独立复现 `Error [0011]` 与 `Error [4044]`）：
    1. `CallExecutionMode` 新增 `Unspecified`（省略 JSON `execution_mode` 字段时使用）；
    2. `UnverifiableReason` 新增 `AmbiguousDuplicateCallId`；
    3. `AnswerProvenanceSummary` 新增 `not_applicable : Bool`。
  - 最小新接口消费参考见 [`provenance_test.mbt`](provenance_test.mbt) 中的 `minimal new-API provenance consumer` 用例。

---

## 报告定位规则与 API 返回契约

请严格区分 **报告输出** 与 **内存结构体/辅助函数返回值**：

1. **轨迹匿名引用**：
   - `render_markdown` 与 `render_json` **绝不回显原始 `trajectory_id`**，而是输出 16 位小写十六进制 FNV-1a 指纹 `traj#<hex>`（JSON 字段名为 `trajectory_ref`）。
   - 内存结构体 `Finding.trajectory_id` 保留原始轨迹 ID（仅当调用方自行使用结构体时可见）。
2. **从 `1` 开始的序号定位（1-based）**：
   - `Finding.location` 统一采用 **1-based** 序号，不嵌入原始 `role` 或 `call_id`：
     - 轮次级：`turn[1]`、`turn[1].role`、`turn[1].turn_index`、`turn[1].timestamp`、`turn[1].content`、`turn[1].tool_calls`
     - 调用级：`turn[2].call[2]`、`turn[2].call[2].call_id`、`turn[2].call[2].started_at`、`turn[2].call[2].finished_at`、`turn[2].call[2].http_status`、`turn[2].call[2].reported_bytes`、`turn[2].call[2].url`、`turn[2].call[2].content`、`turn[2].call[2].error_snippet`
     - 轨迹级：`overall_status`、`turns`、`domains`、`unresolved_items[1]`、`referenced_call_ids[1]`
     - 数据集级：`dataset`
3. **底层辅助函数返回值（避免直接记录原始匹配值到日志）**：
   - `find_ipv4_leaks`、`find_email_leaks`、`find_local_path_leaks`、`find_structured_secrets` **会返回原始匹配文本/键值**，调用方不得直接写入公开日志。
   - `find_secret_leaks` 返回脱敏后的规则标签（如 `PEM_PRIVATE_KEY`、`structured:api_key`、`Bearer`、`sk-***`），不包含原始凭据值。
   - `has_uncertain_redaction` 返回 `Bool`，与扫描和脱敏共享同一解析函数 `scan_secrets_unified`。

---

## 输入契约与 CLI 使用

核心库为纯 MoonBit；文件读写与格式投影入口使用 Node.js 24（`cli.mjs`）。示例数据均为合成数据。

```sh
moon build --target js
node cli.mjs examples/demo.jsonl --redact clean.jsonl
node cli.mjs clean.jsonl
node cli.mjs --otlp examples/otlp.json

# 核心卖点 60 秒可复现对照演示（自检隐私、步骤、默认 GO、严格 HOLD、修正后 GO）
node scripts/demo_60s.mjs
```

- 默认每行一条 JSON 轨迹（UTF-8，自动剥离可选开头 BOM），要求 `id` 或 `trajectory_id` 以及 `turns` 数组。字段示例见 [`examples/demo.jsonl`](examples/demo.jsonl)。
- CLI 拒绝未知字段、非安全整数、双字段冲突（同时存在 `content` 与 `extracted_full_text`）及含已识别敏感信息的标识符；整文件载入内存。
- 用 `-` 代替输入文件可从 stdin 读取。目标输出文件必须不存在（`flag: 'wx', mode: 0o600`）。
- 退出码：`0` = 最终 `GO`，`1` = `HOLD`，`2` = 参数/输入/IO 错误。请以顶层 `verdict` 与 `written` 为准。
- 原始报告中所有非隐私 P0 阻断及 `R06-UNCERTAIN-BOUNDARY` 会保留在 `blockers` 中；只要存在阻断项，即使脱敏覆盖了文本，仍维持 `verdict: "HOLD"`、`written: false`。
- **[OTLP JSON](https://opentelemetry.io/docs/specs/otlp/) 投影**：仅抽取 `resourceSpans → scopeSpans → spans` 中的字符串与起止时间，每个 span 独立生成一条仅含 `role: "event"` 的轨迹（毫秒精度）。不保留原 OTLP 结构，不检查资源/作用域元数据或父子调用关系。示例为手工构造，未在生产导出上验证。
- 默认 `GO` 条件：`p0_count == 0` 且 `score >= 85`（`100 - 25*p0 - 7*p1 - 2*p2`，下限 `0`）。空数据集与空轮次均阻断。

---

## 完整验证与复现命令

```sh
# 1. 静态检查与多后端核心测试 (51 项)
moon check --deny-warn
moon test --target wasm-gc
moon test --target wasm-gc --release
moon test --target js
moon test --target js --release
moon test --target wasm
moon test --target wasm --release

# 2. 构建 JS bridge、内置演示与 Node CLI 集成测试 (9 项)
moon build --target js
moon run cmd/main --target js
node --test cli.test.mjs

# 3. 外部回归脚本 + 基准 + 落盘残留检查 (读取 JSON pass/residual/echo)
node scripts/verify_external.mjs

# 4. Mooncakes 打包断言 + 独立解压自检 (仅构建本地归档，不执行发布)
node scripts/verify_package.mjs

# 5. 三库联合消费 & 真实三库 60 秒对照演示
cd integration/consumer
moon check --target js --deny-warn
moon run . --target js
moon run . --target wasm-gc

cd ../demo_60s
moon check --target js --deny-warn
moon run . --target js
moon run . --target wasm-gc

# 6. Moon Trace 离线适配器 & 冻结评测管线
cd ../moon_trace
moon check --deny-warn
moon test --target js
moon test --target wasm-gc
moon build --target js
moon run cmd/main --target js
moon run cmd/main --target wasm-gc
cd ../..
node scripts/run_moon_trace_eval.mjs
node scripts/eval_pipeline.mjs
```

### 当前验收方案（单一事实源：[`docs/acceptance-plan.json`](docs/acceptance-plan.json)）

仓库不再签入自带自引用 SHA 的静态“已通过”清单。请使用证据驱动生成器运行并输出到 `_build/acceptance/acceptance-manifest.json`（空目录或未跑套件一律标 `not_run` 且 `overall_ok: false`；失败/截断/过期 SHA 一律标 `failed`）：

```sh
node scripts/generate_acceptance_manifest.mjs --run --strict
```

核心覆盖范围（详见 [`docs/acceptance-plan.json`](docs/acceptance-plan.json)）：
- **原生发布门禁与一致性**：`moon test`（6 组后端）、`verify_publishable_api.mjs`、`verify_parity.mjs`、`verify_standalone_mbt_consumer.mjs`（仓外解压库包 `FULL/B1/B2 = GO,HOLD,ERR`，`js` & `wasm-gc`）。
- **流式等价、压力与规模门禁**：`verify_stream_diff.mjs`、`verify_b2_diff.mjs`、`verify_stress_equiv.mjs`（显式声明流式与全量间 `findings` 顺序不承诺稳定）、`verify_scale_curve_gate.mjs`（18 点精确 `p0_count` / `dup_call_p0` / `unverifiable_citations` / `citation_conserved` 门禁；`bench_scale_curve.mjs` 默认写入 `_build/bench/` 不污染 `docs/`）。
- **OpenHands 统计边界**：冻结 **128** 条命中表 + **v1 120**（零入样层**禁止**全总体估计）+ **v2 120**（19 层全非零，1 个重叠叶值 / 239 个不同叶值，**不可拼接**）。非二元标签（`MIXED`/`UNCLEAR`/`OUT_OF_SCOPE`）出现时正式指标一律 `null`；有限总体区间采用 Bonferroni 精确超几何 95% 同时区间（全净 `ci[1] > 0`，绝非退化 `[0,0]`）；分母明确命名为“未变更字段中的泄漏比例”（不可当作经典 FNR 或推算召回率）。全部真实样本保持 **`confirmed_n=0, formal_precision=null, unchanged_leak_rate=null, recall=null`**。
- **两类独立发行归档（严格分离）**：
  - **纯 MoonBit 核心库归档**（Mooncakes 正式包，零外部依赖）：`_build/publish/baiheyuan2233-trajectlint-0.3.0.zip`（对应 Mooncakes `0.3.0`）
  - **独立本地离线 CLI 归档**（**不在** Mooncakes 包内，发布于 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0)）：`_build/publish/trajectlint-cli-0.3.0.zip`
- **明确未运行 / 待人工事项**：Windows Native（缺 MSVC，Linux Native 由 CI `native-ubuntu` 覆盖）、人工双人复核、独立第三方采用（Group D = `0`）与个人申报书。

### 历史记录（带日期快照，不再作为当前数字）

- 早期 `v0.1`/`v0.2` 迭代快照（如 `51/9`、`69/69`、`12/12`、`9/9`、`cli-e2e` 历史耗时与 `c282820`/`0a7b710` 基准记录）已归档至 [`HACKATHON.md`](HACKATHON.md) 与 [`docs/answer-level-evidence-provenance.md`](docs/answer-level-evidence-provenance.md)。

---

## 核心规则矩阵 (`R00`–`R07`)

| Rule ID | Severity | Checks |
| :--- | :---: | :--- |
| `R00-EMPTY-DATASET` / `R00-EMPTY-TURNS` / `R00-INVALID-ROLE` / `R00-NO-USER-TURN` / `R00-MISSING-USER-ANCHOR` / `R00-INVALID-OVERALL-STATUS` / `R00-INVALID-TURN-INDEX` | **P0** | 非空数据集/轮次、规范小写角色（`user`/`assistant`/`system`/`tool`/`event`）、用户时间锚点、`overall_status` 枚举、严格递增 `turn_index` |
| `R01-TS-FORMAT` / `R01-CALL-TS-FORMAT` / `R01-TURN-ORDER` / `R01-CALL-INVERTED` / `R01-BEFORE-USER` / `R01-AFTER-ASSISTANT` | **P0** | RFC 3339 时间戳（含时区偏移与闰年）及 `user <= started_at <= finished_at <= assistant` 因果顺序 |
| `R01-CALL-OVERLAP` | **P1** | 同轮顺序工具调用时间区间重叠 |
| `R02-DUP-CALL-ID` / `R02-ORPHAN-REF` | **P0** | 批级全局唯一 `call_id` 与轨迹级引用存在性 |
| `R03-MECHANICAL-INTERVAL` | **P1** | 连续 ≥ 3 轮回答延迟完全恒定（疑似合成时间戳） |
| `R04-TRUNCATED` | **P0** | 硬截断标记（`[...truncated...]`） |
| `R04-BYTE-MISMATCH` / `R04-TINY-CONTENT` / `R04-NAV-CHROME` / `R04-SPA-SHELL` / `R04-DUP-CONTENT` | **P1** | UTF-8 精确字节校验、导航/SPA 噪声及单轨迹内正文 FNV-1a 去重 |
| `R05-HTTP-STATUS-RANGE` / `R05-HTTP-STATUS-CONFLICT` | **P0** | HTTP 状态码范围及 `success` 与非 2xx/3xx 冲突 |
| `R05-EMPTY-ERR-SNIPPET` / `R05-STATUS-CONFLICT` | **P1（默认）/ P0（严格）** | 失败证据摘要非空及任务状态一致性：默认 `audit_trajectories` 匹配 `(tool_name, url)` 与 `started_at >= failed.finished_at`（未恢复报 `P1Warning`）；严格 `--provenance-strict` 进一步要求有效交付时间 `<= last_assistant_ms + skew`，未恢复升为 `P0Critical` 强制 `HOLD` |
| `R06-PII-IP` / `R06-PII-EMAIL` / `R06-PII-PATH` / `R06-SECRET` / `R06-UNCERTAIN-BOUNDARY` | **P0** | 全字段统一 4 类检测（`turn.content`、`url`、`content`、`error_snippet`、`unresolved_items`）：统一解析入口 `scan_secrets_unified`；RFC 8259 键名解码（含 `\uXXXX` 与代理对）与递归 JSON 值解析（字符串/数字/混合数组/嵌套对象，未闭合或畸形触发 `HOLD`）；仅放行完整占位符，拦截 `[REDACTED]...` 部分遮蔽；显式敏感键短值保护（保留 `api_key= ` 空示例）；全盘符与 POSIX `/Users/`/`/home/`/`/root/` 保留句末标点；URL 内 IPv4（含 `request=https://...` 日志前缀）与非 URL `Product/x.y.z.w` / `RFC <num> x.y.z.w` 区分；报告零回显 |
| `R06-COACHING` | **P1** | 脚本化凑轮引导语检测 |
| `R07-LOW-DIVERSITY` | **P1** | 可选最小唯一来源域名多样性检查（`AuditConfig.min_unique_domains`） |

---

## 产品策略与已知剩余限制

1. **已声明保守误伤（不维护软件名白名单）**：
   - `R02`（`OpenSSL 3.0.2.1 and Node.js 20.11.1.2`）：无 `v`/`version`/`release`/`build`/`Section`/`RFC <num>`/`/` 标记的空格分隔 `<Word> <a.b.c.d>` 与 `host 10.33.0.42` 词法等价，保持保守拦截。
   - `R03`（`sk-learn.models`）：独立 `sk-learn` 与 `sk-learn/docs/intro` 已放行；点号后缀与 `privacy_test.mbt` 中要求拦截的 `sk-learn.foo` 词法等价，保持保守拦截。
2. **已知未覆盖盲区**：
   - 双重转义 JSON-in-JSON（如 `{\"api_key\":\"...\"}`）、Base64/Hex/URL 编码凭据或跨字段/跨轮次拆分的凭据。
   - YAML/TOML/XML/INI 等非 JSON 结构格式，以及不在敏感键名列表中的自定义业务键名。
   - 裸 IPv6 地址、无路径分隔符/扩展名的无引号多词本地路径、无前缀/无键名上下文的高熵随机字符串。
   - 外层对象未闭合但敏感键自身值已闭合的情况（如 `{"api_key":"ok","other":"unclosed`）不会触发 `R06-UNCERTAIN-BOUNDARY`。
   - **全部测试通过不等于形式化匿名化证明**：复查复用同一套规则，公开发布数据前仍需人工抽检。

---

## 项目结构

- `types.mbt` / `timestamp.mbt` / `scanner.mbt` / `parser.mbt` / `auditor.mbt` / `stats.mbt` / `reporter.mbt` — 纯 MoonBit 核心库
- `cmd/main/main.mbt` — 4 场景演示程序 (`TrajectLint v0.3.0`)
- `cmd/bridge/bridge.mbt` — JS ESM 桥接导出 (`audit`, `audit_provenance`, `redact`, `stream_*`, `b2_*`)
- `cli.mjs` / `cli.test.mjs` / `trajectlint_validate.mjs` — Node.js 24 CLI、共享严格验证器与 11 项端到端测试
- `evaluate.mjs` — 开发集与保留集基准脚本
- `scripts/verify_external.mjs` — CI 外部回归、基准与落盘残留门禁脚本
- `review/` — 8 组独立外部回归脚本（全部合成数据）
- `integration/` — 三库联合消费工作区示例（`moon_scrub` + `mooneval` + 本地 `trajectlint`）
- `docs/answer-level-evidence-provenance.md` — Phase 2 回答级证据追溯设计规范、复杂度分析与实测基准
- `provenance.mbt` / `provenance_test.mbt` — Phase 2 纯 MoonBit 回答级证据追溯实现与测试
- `scripts/bench_provenance.mjs` — Phase 2 严格模式规模化吞吐基准脚本
- `scripts/demo_60s.mjs` — 60 秒可复现对照演示脚本（隐私 + 步骤 + 默认 GO + 严格 HOLD + 修正 GO）
- `docs/ecosystem-adoption-plan.md` — 公开仓库调研、`moon-trace` 映射方案与冻结本地实测协议
- `.moonignore` — Mooncakes 发布归档排除规则（剔除嵌套 `integration/` 与开发脚本）
- `HACKATHON.md` — 黑客松申报、验收与复核记录

---

## 来源、许可与生态边界

- **本仓库许可**：[Apache-2.0](LICENSE)（与 `moon.mod` 一致）。
- **外部测试脚本 (`review/*.mjs`)**：来源于项目独立代码审阅过程（`0c2d594`、`47496d3`、`f642826`、`4ed25cd`、`d1bd81c`），仅含合成数据与虚构占位标记，原样纳入仓库回归，未修改测试预期。
- **消费端外部依赖 (`integration/consumer/moon.mod`)**：仅声明依赖、未打包源码——[`123123213weqw/moon_scrub@0.5.2`](https://github.com/yyqdbngt/moon-scrub) 与 [`moonbitstack/mooneval@0.2.2`](https://github.com/moonbitstack/mooneval)，遵循各自开源许可。
- **与同账号 [`TraceCheck`](https://github.com/baiheyuan2233/TraceCheck) 的边界**：`TraceCheck` 验证引文与离线快照之间的 UTF-8 字节半开区间逐字匹配；`trajectlint` 检查工具调用存在性、因果时序、失败恢复与发布前隐私风险。两者输入模型、判定对象与交付模块完全独立，不重复申报。
- **关于外部采用**：目前尚无可核实的第三方独立维护项目采用记录。

## License

Apache-2.0

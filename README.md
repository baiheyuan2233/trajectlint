# TrajectLint (`v0.2.0`)

**Agent 轨迹因果完整性与隐私审计引擎**  
**Pure MoonBit Agent Trajectory Causal Integrity & Privacy Audit Engine**

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![Language: MoonBit](https://img.shields.io/badge/Language-MoonBit-purple.svg)](https://www.moonbitlang.com/)
[![Version: 0.2.0](https://img.shields.io/badge/Version-0.2.0-green.svg)](moon.mod)

TrajectLint 是一个纯 MoonBit（核心库零外部依赖）实现的 **Agent 轨迹发布前审计引擎**。面向把工具调用日志整理为评测集、回放集或故障样本的开发者，通过一次 `audit_jsonl` 或 `audit_trajectories` 调用，发现单看每条记录似乎正常、合在一起却矛盾的 **时间因果冲突、调用引用断链、失败未恢复与隐私残留**。

## 60 秒离线快速上手（独立 CLI 发行包，零 `npm install` / 零 `moon.work`）

从独立 CLI 发行包 `_build/publish/trajectlint-cli-0.2.0.zip`（与 Mooncakes 纯库归档分离，含 `.mjs` ESM 桥与显式 `"type": "module"` `package.json`，已在 `commonjs` / `module` / 无 `package.json` 父目录中实测通过）解压后直接运行：

```sh
node dist/cli.mjs --provenance-strict --stream examples/future_evidence.jsonl
```

同一份轨迹的 4 组同源受控对照（由 [`scripts/demo_controlled_comparison.mjs`](scripts/demo_controlled_comparison.mjs) 实时调用真实 MoonBit 桥生成）：

| 变体 | 基础审计 | 兼容 Provenance | 严格 Provenance | 触发规则 | 哨兵回显 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `privacy_only`（仅含邮箱残留） | `HOLD` (75) | `HOLD` (75) | `HOLD` (75) | `R06-PII-EMAIL` | `false` |
| `future_evidence_only`（仅跨轮引用未来结果） | `GO` (100) | `HOLD` (75) | `HOLD` (75) | `R08-FUTURE-EVIDENCE` | `false` |
| `missing_citations_only`（仅缺回答引用） | `GO` (100) | `GO` (96) | `HOLD` (50) | `R08-UNVERIFIABLE-EVIDENCE` | `false` |
| `fixed_clean_control`（修复后洁净对照） | `GO` (100) | `GO` (100) | `GO` (100) | 无 | `false` |

- **适用边界**：`GO` 仅针对被扫描的输入数据与规则覆盖范围；公开数据集 `OpenHands/openhands-feedback` 因缺时区/引用/投递字段，回答级追溯显式标为 `unavailable`；不验证语义真伪或事实正确性。
- **失败退出码**：`0` = 最终 `GO`，`1` = `HOLD`（含隐私、因果、不确定边界及严格模式不可核验），`2` = 参数/输入结构/重复结构键/快照篡改/IO 错误（独立发行包内缺失或损坏 `.mjs` 桥时绝不回退仓库 `_build/`，直接 stderr 结构化 JSON + 退出 `2`）。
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
| **已实现并已验证 (`离线适配器`)** | **Moon Trace 离线适配器与冻结评测管线** ([`integration/moon_trace/`](integration/moon_trace/README.md)) | 面向 `guo-dong-123/moon-trace@0.1.3`（MIT）导出格式（Group A：32 条合成输入轨迹 / 64 个 Span，SHA256 已锁定）的纯 MoonBit 只读解析、作用域 ID 投影、结构/时序/隐私审计及显式 sidecar 对照；`scripts/eval_pipeline.mjs` 严格分离 **A/B/C/D** 四组（`C=0`、`D=0` 如实披露） |
| **待完成（外部发布动作）** | **Mooncakes.io 正式发布** | `node scripts/verify_package.mjs` 已通过（含独立解压测试）；因本机尚未执行 `moon login`，`baiheyuan2233/trajectlint@0.2.0` **尚未发布到 mooncakes.io**（见 [`docs/release-checklist.md`](docs/release-checklist.md)） |

---

## 安装与消费（区分 MoonBit 库与 Node CLI）

当前仓库 `baiheyuan2233/trajectlint@0.2.0` **尚未发布到 Mooncakes 注册表**（需维护者完成 `moon login && moon publish`）。

- **MoonBit 核心库（发布前本地 workspace 方式）**：参考 [`integration/moon.work`](integration/moon.work) 与 [`integration/consumer/`](integration/consumer/main.mbt)。发布归档通过 [`.moonignore`](.moonignore) 排除了 `integration/`、`review/`、`scripts/`、`docs/` 等开发目录，确保安装包自身不携带嵌套模块或本地工作区依赖。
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

### 当前验证摘要（基于 `v0.2.0` 工作树）

- **MoonBit 核心测试**：**69/69** 通过（含默认组织域名邮箱拦截与显式豁免单测、流式会话跨批重复 `call_id` 撤销单测、B2 JSON 转义与强制哈希桶冲突单测；`wasm-gc` / `js` / `wasm`，debug 与 `--release` 共 6 组）。
- **Node CLI 集成测试** (`cli.test.mjs`)：**11/11** 通过（含 `review-28dfc2e` 新增 12 例时间边界/时区/生命周期/批次/空 ID 断言及 `--provenance-strict` 跨轮未来证据阻断）。
- **60 秒对照演示**：
  - 独立 JS CLI (`node scripts/demo_60s.mjs`)：5 拍全部断言通过（明确标注仅使用本地 `trajectlint redact` 指定字段检查与步骤名对照，不冒充外部库调用）。
  - 真实三库纯 MoonBit (`integration/demo_60s`)：调用真实 `moon_scrub@0.5.2`、`mooneval@0.2.2` 与 `trajectlint@0.2.0`（默认 `GO` 100 → 严格 `HOLD` 75 捕获 `R08-FUTURE-EVIDENCE` → 修正对照 `GO` 100），双后端 `js` / `wasm-gc` 通过。
- **隔离进程规模化与内存基准** (`node scripts/bench_provenance.mjs --profile both --runs 5`，`strict_provenance: true`，AMD Ryzen 9 8945HX，Node v24.22.2，`moon 0.1.20261218`)：
  - `js-release-bridge`：100 条 `38.31 ms`（`6.93 MiB/s`, `85,636 KiB` RSS）、1,000 条 `319.15 ms`（`8.40 MiB/s`, `239,132 KiB` RSS）、5,000 条 `1,572.51 ms`（`8.59 MiB/s`, `309,440 KiB` RSS）、10,000 条 `3,112.61 ms`（`8.69 MiB/s`, `592,540 KiB` RSS）；单条长轨迹（2,000 调用/引用）`153.45 ms`（`8.27 MiB/s`, `230,268 KiB` RSS）。
  - `js-debug-bridge`：100 / 1,000 / 5,000 / 10,000 条分别 `42.74 / 391.61 / 1,827.11 / 3,620.42 ms`；单条长轨迹 `166.76 ms`。
  - `debug-cli-e2e`：100 条 `208.56 ms`（`1.27 MiB/s`）、1,000 条 `832.91 ms`（`3.22 MiB/s`）。完整原始运行数组见 [`docs/answer-level-evidence-provenance.md`](docs/answer-level-evidence-provenance.md)。
- **内置合成基准** (`evaluate.mjs`)：
  - 开发集 `--dev`（19 阳性 / 17 阴性）：`miss=0, residual=0, damage=0`
  - 保留集（18 阳性 / 16 阴性）：`miss=0, residual=0, damage=0`（注：均由项目内编写，组织域名邮箱已迁为阳性，不代表独立外部准确率。）
- **外部回归套件** (`node scripts/verify_external.mjs`)：**13/13** 门禁通过；8 组 `review/*.mjs` 合计 **106/108** 符合预期（0 敏感残留、0 报告回显，2 项已声明保守误伤）：
  - `review/boundary-23.mjs`：**21/23**（仅 `R02`、`R03` 两项保守政策误伤，`R04b` 保持通过）
  - `review/check-0c2d594.mjs`：**14/14**
  - `review/extra-47496d3.mjs`：**10/10**
  - `review/new-13.mjs`：**13/13**
  - `review/followup-13.mjs`：**13/13**
  - `review/quarter14.mjs`：**14/14**（修复前 `d1bd81c` 为 11/14；已关闭 `partial-mask`、`escaped-key`、`short-pin`）
  - `review/spacing84.mjs`：**6/6**（修复前 `84dd55b` 为 4/6；已关闭 `password= 527` 与 `api_key= DemoValue8432`，保留行尾空值与空示例）
  - `review/policy-email.mjs`：**15/15**（关闭 `ietf.org`/`w3.org` 默认豁免与原样落盘；覆盖大写、子域名、仿冒域名、全字段与组织 URL 保留）
- **Moon Trace 离线适配器与冻结评测管线** (`node scripts/eval_pipeline.mjs`)：
  - **Group A（真实库格式 / 合成输入，32 条轨迹 / 64 Span）**：`structure=GO`, `privacy=HOLD`（检出 32 处输入 IPv4；32 处 `review@example.org` 透明单列计数），`scoped_mapping={unique_scoped_ids:64, scoped_id_collisions:0, cross_trace_local_id_reuses:2, reverse_mapping_verified:true}`，`root_end_delta_ms={0:4, 1:28}`，`action="read_only_audit"`，`publishable=false`，`answer_provenance=unavailable (not_applicable=true)`。
  - **Group B（确定性注入变体与对照）**：`verify_external` **13/13**（8 组套件共 **108** 行，实际观测 `observed_residual_count=0, observed_echo_count=0`）、Moon Trace 变体 **9/9**、独立 sidecar **4/4**、真实 Trace+Sidecar 配对对照 **6/6**、`verify_moon_trace_cases.mjs` **24/24**。
  - **Group C（公开许可真实日志 — [`OpenHands/openhands-feedback`](https://huggingface.co/datasets/OpenHands/openhands-feedback/blob/main/README.md)，MIT，修订 `facf45600d625510b98222ec584a8c9ac59272a2`，`train 0..31`，仅存聚合统计零原始数据）**：32 行 / 1,902 事件 / 3,763 非空字符串（87,402,892 字节；`canonical_sha256=aff51a5d9358292c62f3674b578e8b5fdc7092caf23aee130ba9745bbc598a4a`）；`16 KiB / 160 KiB / 6 MiB` 依次命中 **68 / 100 / 136** 个字符串（跳过 **99 / 53 / 0**，`non_idempotent=0`），`with_timezone=0 / with_citations=0 / with_delivery=0 -> answer_provenance=unavailable`。**自然规则命中 ≠ 已人工确认泄漏（`human_confirmed_leaks=0`）**；另支持 `--external-jsonl <path>` 逐行混合格式只读评测（含 `--require-external-coverage` 门禁）。
  - **Group D（独立第三方维护者采用）**：`0`。
  - **双 60 秒答辩演示**：[`scripts/demo_60s.mjs`](scripts/demo_60s.mjs)（本地合成对照）、[`integration/demo_60s/`](integration/demo_60s/main.mbt)（真实三库纯 MoonBit 对照）与 [`scripts/demo_60s_real_world.mjs`](scripts/demo_60s_real_world.mjs)（OpenHands 聚合覆盖边界 + 真实 Trace+Sidecar 配对错引拦截）。
- **核心测试与回归**：核心 `*.mbt` **69/69**（6 组 backends，`stream_test.mbt` + `b2_twopass.mbt`）、`cli.test.mjs` **11/11**、`verify_external.mjs` **13/13**、`verify_moon_trace_cases.mjs` **24/24**、`verify_pair_cases.mjs` **20/20**、`verify_openhands_cases.mjs` **14/14**、`verify_stream_equivalence.mjs` **5/5**、`verify_stream_diff.mjs`（**18 固定 + 状态机 + 2,100 截断 + 120 随机 + 20 逆序**）、`verify_cli_contracts.mjs`（**15×2 schema + 分帧 + 8 联合 sidecar**）、`verify_openhands_review.mjs` **12/12**（`61 + 67 = 128` 双窗口清单与严格门禁）、`verify_eval_pipeline.mjs` **4/4**、`verify_cli_bundle.mjs` **9/9**（外部空目录 + 含空格路径）。
- **统一只读入口与流式模式**：
  - `node cli.mjs --stream [--provenance|--provenance-strict] FILE|-`：默认模式与 `audit()` 等价；共享 `validateRow` 严格输入合同，只读路径零 `structuredClone`/脱敏；拒绝 `--stream` 与 `--redact`/`--otlp` 混用（退出码 `2`）。
  - `node scripts/audit_unified.mjs [--format auto|trajectlint|moon_trace|openhands] [--sidecar FILE] FILE|-`：统一三格式只读审计入口；`--sidecar` 同步运行源 Trace 隐私/结构审计与配对验证，源不可发布时绝不被配对 `GO` 掩盖（退出码 `0=GO`, `1=HOLD/INCOMPLETE/UNAUDITABLE`, `2=ERROR`）。
- **双公开窗口清单（`OpenHands/openhands-feedback` MIT，`docs/openhands-review-manifest.json`）**：
  - 窗口 `0..31`（61 条空白分层样本）+ 窗口 `32..63`（67 条空白分层样本）合计 **128 条**；未变更值负抽样计划已登记（120 条待审）。正式精确率仅在全层 100% 双人一致或仲裁完成时输出，当前 **`confirmed_n=0, formal_precision=null, recall=null, independent_maintainer_adoption=0`**。
- **两类独立发行归档（严格区分）**：
  - **纯 MoonBit 核心库归档**（Mooncakes 候选）：`_build/publish/baiheyuan2233-trajectlint-0.2.0.zip`（零外部依赖，`.gitattributes` 统一 LF，两次打包逐文件哈希一致）。
  - **独立本地离线 CLI 归档**（**不在** Mooncakes 包内）：`_build/publish/trajectlint-cli-0.2.0.zip`（含 `cli.mjs`、`audit_unified.mjs`、三座 JS release 桥、`manifest.json` 哈希清单）。
- **核心包边界**：`integration/moon_trace` 与 `integration/openhands` 均为独立子模块，**不在**核心 Mooncakes 归档内；核心 `moon.mod` 保持零外部依赖。
- **Native 后端**：本机 Windows 无 MSVC（MinGW 编译 MoonBit Windows 运行时报错 `#error "Currently only MSVC is supported on Windows"`），WSL `Ubuntu-22.04` 未安装 `moon`；Linux Native 验证已加入独立 GitHub Actions 任务 `native-ubuntu`。
- **三库联合消费** (`integration/consumer`)：`valid` 放行，`late`、`missing`、`wrong_step`、`both` 均按预期拦截（`js` 与 `wasm-gc` 双后端通过）。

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
- `cmd/main/main.mbt` — 4 场景演示程序 (`TrajectLint v0.2.0`)
- `cmd/bridge/bridge.mbt` — JS ESM 桥接导出 (`audit`, `redact`)
- `cli.mjs` / `cli.test.mjs` — Node.js 24 CLI 与 9 项端到端测试
- `evaluate.mjs` — 开发集与保留集基准脚本
- `scripts/verify_external.mjs` — CI 外部回归、基准与落盘残留门禁脚本
- `review/` — 7 组独立外部回归脚本（全部合成数据）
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

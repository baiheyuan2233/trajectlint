# TrajectLint (`v0.2.0`)

**Agent 轨迹因果完整性与隐私审计引擎**  
**Pure MoonBit Agent Trajectory Causal Integrity & Privacy Audit Engine**

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![Language: MoonBit](https://img.shields.io/badge/Language-MoonBit-purple.svg)](https://www.moonbitlang.com/)
[![Version: 0.2.0](https://img.shields.io/badge/Version-0.2.0-green.svg)](moon.mod)

TrajectLint 是一个纯 MoonBit（核心库零外部依赖）实现的 **Agent 轨迹发布前审计引擎**。面向把工具调用日志整理为评测集、回放集或故障样本的开发者，通过一次 `audit_jsonl` 或 `audit_trajectories` 调用，发现单看每条记录似乎正常、合在一起却矛盾的 **时间因果冲突、调用引用断链、失败未恢复与隐私残留**。

---

## 状态总览：已实现 vs 规划中

| 状态 | 能力范围 | 说明 |
| :--- | :--- | :--- |
| **已实现并已验证 (`v0.2.0`)** | `R00`–`R07` 轨迹级因果、引用、结构、状态恢复审计 | RFC 3339 时间戳解析、`user <= started_at <= finished_at <= assistant`、全局唯一 `call_id`、轨迹级 `referenced_call_ids` 存在性校验、同 URL 有序重试恢复 |
| **已实现并已验证 (`v0.2.0`)** | 统一结构化隐私扫描、脱敏与不确定边界阻断 | 递归 RFC 8259 JSON 值解析（含 `\uXXXX` 键名解码、数字/混合数组/嵌套对象）、完整占位符精确匹配、敏感键短值保护、Header/Query/PEM/Bearer、全盘符及 POSIX 路径、IPv4/Email、截断/未闭合容器保守 `HOLD` |
| **已实现并已验证 (`v0.2.0`)** | JS Bridge、Node CLI、OTLP 单 span 投影与外部回归 CI | 仅在最终 `GO` 时以 `wx`/`0o600` 写出新文件；CI 显式构建 JS 桥并运行 `node scripts/verify_external.mjs` 检查 `pass`/`residual`/`echo` 与落盘文件 |
| **已实现并已验证 (`v0.2.0`)** | 三库联合消费集成示例 ([`integration/`](integration/README.md)) | 通过本地 `integration/moon.work` 联合运行 `moon_scrub@0.5.2` + `mooneval@0.2.2` + `trajectlint@0.2.0`（5 条合成对照场景） |
| **已实现并已验证 (`Phase 2`)** | **Answer-level Evidence Provenance（回答级证据追溯）** | 纯 MoonBit [`provenance.mbt`](provenance.mbt) + `cli.mjs --provenance` / `--provenance-strict`：拦截跨轮未来证据引用（`R08-FUTURE-EVIDENCE`）、统一交付时间校验（违规引用不计入 `verified_citations`）、合法并行（`parallel_group`）、显式 `retry_of` 恢复/错序/跨目标/环检测、时钟偏差容忍及严格模式 `P0` 三态阻断；旧 `v0.2.0` 核心 API 保持不变（`integration/consumer/main.mbt` 零改动通过），Phase 2 增量 API 迁移说明见下文 |
| **规划/调研完成（未获外部采用）** | **60 秒对照演示与生态调研** | [`scripts/demo_60s.mjs`](scripts/demo_60s.mjs) 与 [`docs/ecosystem-adoption-plan.md`](docs/ecosystem-adoption-plan.md)（调研公开仓库与接入协议；**尚无可核实的第三方独立采用记录**） |
| **待完成（外部发布动作）** | **Mooncakes.io 正式发布** | 本地 `moon package --list` 已通过；因本机尚未执行 `moon login`，`baiheyuan2233/trajectlint@0.2.0` **尚未发布到 mooncakes.io** |

---

## 安装与消费（区分 MoonBit 库与 Node CLI）

当前仓库 `baiheyuan2233/trajectlint@0.2.0` **尚未发布到 Mooncakes 注册表**（需维护者完成 `moon login && moon publish`）。

- **MoonBit 核心库（发布前本地 workspace 方式）**：参考 [`integration/moon.work`](integration/moon.work) 与 [`integration/consumer/`](integration/consumer/main.mbt)。发布归档通过 [`.moonignore`](.moonignore) 排除了 `integration/`、`review/`、`scripts/`、`docs/` 等开发目录，确保安装包自身不携带嵌套模块或本地工作区依赖。
- **Node CLI（从仓库检出目录运行）**：`cli.mjs` 与 `cmd/bridge` 位于仓库中（不在 Mooncakes 纯库归档内），在仓库根目录运行 `moon build --target js` 后通过 `node cli.mjs ...` 使用。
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

# 4. Mooncakes 打包检查 (仅构建本地归档，不执行发布)
moon package --list

# 5. 三库联合消费集成验证
cd integration/consumer
moon check --target js --deny-warn
moon run . --target js
moon run . --target wasm-gc
```

### 当前验证摘要（基于 `v0.2.0` 工作树）

- **MoonBit 核心测试**：**63/63** 通过（含 9 组 `provenance_test.mbt` 回归与新接口最小消费测试；`wasm-gc` / `js` / `wasm`，debug 与 `--release` 共 6 组）。
- **Node CLI 集成测试** (`cli.test.mjs`)：**11/11** 通过（含 `review-28dfc2e` 新增 12 例时间边界/时区/生命周期/批次/空 ID 断言及 `--provenance-strict` 跨轮未来证据阻断）。
- **60 秒对照演示** (`node scripts/demo_60s.mjs`)：5 个节点全部断言通过（隐私干净 + 步骤一致 + 默认 `GO` + 严格 `HOLD` 捕获 `R08-FUTURE-EVIDENCE` + 修正对照 `GO`）。
- **规模化基准** (`node scripts/bench_provenance.mjs`, `js-debug-bridge`, `strict_provenance: true`)：100 条 `69.93 ms`（3.80 MiB/s）、1,000 条 `505.64 ms`（5.30 MiB/s）、5,000 条 `2,122.55 ms`（6.37 MiB/s，含 30,000 调用与 30,000 引用）。
- **内置合成基准** (`evaluate.mjs`)：
  - 开发集 `--dev`（17 阳性 / 17 阴性）：`miss=0, residual=0, damage=0`
  - 保留集（16 阳性 / 16 阴性）：`miss=0, residual=0, damage=0`（注：均由项目内编写，不代表独立外部准确率。）
- **外部回归套件** (`node scripts/verify_external.mjs`)：**91/93** 符合预期（0 敏感残留、0 报告回显，2 项已声明保守误伤）：
  - `review/boundary-23.mjs`：**21/23**（仅 `R02`、`R03` 两项保守政策误伤，`R04b` 保持通过）
  - `review/check-0c2d594.mjs`：**14/14**
  - `review/extra-47496d3.mjs`：**10/10**
  - `review/new-13.mjs`：**13/13**
  - `review/followup-13.mjs`：**13/13**
  - `review/quarter14.mjs`：**14/14**（修复前 `d1bd81c` 为 11/14；已关闭 `partial-mask`、`escaped-key`、`short-pin`）
  - `review/spacing84.mjs`：**6/6**（修复前 `84dd55b` 为 4/6；已关闭 `password= 527` 与 `api_key= DemoValue8432`，保留行尾空值与空示例）
- **Native 后端**：未验证（本机 MinGW 环境在编译 MoonBit Windows 运行时时要求 MSVC）。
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

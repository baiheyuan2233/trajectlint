# TrajectLint

**Pure MoonBit AI Agent Trajectory Linter, Causal Timestamp Verifier, and Context-Aware PII Redaction Auditor**  
纯 MoonBit 实现的 **AI Agent 轨迹数据集质检、因果时序校验与上下文感知隐私脱敏审计引擎**。

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![Language: MoonBit](https://img.shields.io/badge/Language-MoonBit-purple.svg)](https://www.moonbitlang.com/)

---

## 本地检查与复查

核心库使用 MoonBit，文件入口使用 Node.js 24。安装 MoonBit 后，在仓库根目录运行以下命令。示例数据均为合成数据。

```sh
moon build --target js
node cli.mjs examples/demo.jsonl --redact clean.jsonl
node cli.mjs clean.jsonl
node cli.mjs --otlp examples/otlp.json
```

第二行应返回首次 HOLD、复查 GO 和 written=true。它同时保留 Section 5.3.2.1 并替换后面的同值 IP。目标文件必须不存在。第四行包含模拟 IP，预期退出码为 1。用 - 代替输入文件名可从标准输入读取。文件整体载入内存，输入为 UTF-8。退出码 0 表示最终 GO，1 表示 HOLD，2 表示参数、文件或输入错误。以顶层 verdict 为准。原始报告中的非隐私 P0 会保留在 blockers 中，即使脱敏覆盖了截断标记，也不会写出文件。仅在最终 GO 时写出新文件。报告按从 0 开始的轨迹、轮次和调用序号定位，不回显原始 ID。

默认每行一条轨迹，要求 id 或 trajectory_id 以及 turns 数组。字段示例见 [demo.jsonl](examples/demo.jsonl)。CLI 拒绝未知字段及包含已识别敏感信息的标识符。MoonBit 直接调用只审计模型已解析的字段。检查消息、工具正文、错误片段、URL 与 unresolved_items。默认 GO 要求没有 P0 且得分至少 85。空输入和空轮次均阻断。分数只反映规则命中情况。

[OTLP JSON](https://opentelemetry.io/docs/specs/otlp/) 入口仅投影 resourceSpans → scopeSpans → spans 中的字符串和起止时间，每个 span 单独形成一条轨迹，时间精度为毫秒。输出为本项目 JSONL。不会保留原 OTLP 结构，不检查资源或作用域元数据、父子关系。示例为自行构造，未在生产导出文件上验证。

### 评测与边界

```sh
moon test --target wasm-gc
moon test --target js
node --test cli.test.mjs
node evaluate.mjs --dev
node evaluate.mjs
```

先构建 JS。开发集 34 条，首次测试有 2 条残留、2 条误伤，修订后开发集 17 个敏感标记均消失、17 条良性文本保持不变。对独立出现的 sk-learn 包名做了边界判断，带密钥后缀或作为 Bearer 值时仍拦截。第二批 32 条合成样本在修订后编写，未用于调参。每类 4 个敏感值、4 个良性片段。对照组为 evaluate.mjs 中的简单正则。miss 表示敏感输入完全未改，residual 表示指定测试串仍存在，damage 表示良性输入被改动。第二批结果如下。

|方法|漏检|测试串残留|良性误伤|
|---|---:|---:|---:|
|简单正则|4/16|4/16|9/16|
|trajectlint|0/16|0/16|0/16|

样本由项目内编写，不代表外部评测。未知密钥、编码或拆分的内容、未加引号的含空格路径、IPv6 等可能漏检。复查沿用同一套规则，GO 不能作为匿名化证明。分享数据前仍需人工复核。find_ipv4_leaks 和 find_email_leaks 会返回原值，避免直接记录其结果。路径、密钥查询函数返回占位符，Finding.trajectory_id 改为序号标签。重复正文在每条轨迹内按字符串相等判断，跨轨迹分别计数。

## Rule Matrix / 核心规则矩阵

| Rule ID | Severity | What It Verifies |
| :--- | :---: | :--- |
| `R00-EMPTY-DATASET` / `R00-EMPTY-TURNS` / `R00-INVALID-ROLE` / `R00-NO-USER-TURN` / `R00-MISSING-USER-ANCHOR` / `R00-INVALID-OVERALL-STATUS` / `R00-INVALID-TURN-INDEX` | **P0** | Strict schema, canonical lowercase role (`user`/`assistant`/`system`/`tool`/`event`), user anchor, `overall_status`, and strictly increasing `turn_index` gates |
| `R01-TS-FORMAT` / `R01-TURN-ORDER` / `R01-BEFORE-USER` / `R01-AFTER-ASSISTANT` | **P0** | Timestamp checks (UTC + offsets + leap years) and causal order `user <= started_at <= finished_at <= assistant` |
| `R01-CALL-OVERLAP` | **P1** | Overlapping sequential tool call intervals within a turn |
| `R02-DUP-CALL-ID` / `R02-ORPHAN-REF` | **P0** | Batch-wide uniqueness of `call_id` and provenance reference integrity |
| `R03-MECHANICAL-INTERVAL` | **P1** | Zero-variance constant assistant response latency across ≥ 3 turns |
| `R04-TRUNCATED` | **P0** | Hard content truncation markers (`[...truncated...]`) |
| `R04-BYTE-MISMATCH` / `R04-TINY-CONTENT` / `R04-NAV-CHROME` / `R04-SPA-SHELL` / `R04-DUP-CONTENT` | **P1** | Exact UTF-8 byte verification, SPA/nav noise detection, and per-trajectory body equality |
| `R05-HTTP-STATUS-RANGE` / `R05-HTTP-STATUS-CONFLICT` | **P0** | Rejects out-of-range HTTP status codes or `status: "success"` paired with 4xx/5xx HTTP status |
| `R05-EMPTY-ERR-SNIPPET` / `R05-STATUS-CONFLICT` | **P1** | Non-empty sanitized failure snippets and task-level `overall_status` alignment (allows `success` only when every failed call is recovered by a later valid `success` call to the exact same URL with `started_at >= failed.finished_at` and `unresolved_items` is empty) |
| `R06-PII-IP` / `R06-PII-EMAIL` / `R06-PII-PATH` / `R06-SECRET` / `R06-UNCERTAIN-BOUNDARY` | **P0** | Uniform 4-detector span-based scanner across `turn.content`, `url`, `content`, `error_snippet`, and `unresolved_items`: unified secret pass sharing scanning, redaction, and uncertainty gating; recursive RFC 8259 JSON value parser under sensitive keys (strings, numbers replaced as valid JSON strings, mixed arrays, nested objects preserving distinct field names, conservative `HOLD` on unclosed strings/arrays/objects or malformed values); any Windows drive `[A-Za-z]:\Users\`, POSIX `/Users/`/`/home/`/`/root/` preserving trailing punctuation; Header/Query/PEM/Bearer secrets (fail-closed on arbitrary lowercase words followed by prose such as `Bearer <token> expired`, only exempting RFC 6750 protocol grammar nouns in sentence context); URL-path IPv4s caught even inside prefixed log tokens (`request=https://.../192.0.2.83`), `0.0.0.0` allowed while bare `0.x.y.z` flagged, non-URL `Product/x.y.z.w` & `RFC <num> x.y.z.w` preserved — without echoing raw identifiers |
| `R06-COACHING` | **P1** | Scripted turn-padding / agent coaching phrase detection |
| `R07-LOW-DIVERSITY` | **P1** | Configurable minimum unique source domain diversity check (`AuditConfig.min_unique_domains`) |

---

## Quick Start / 快速运行

### Prerequisites
Install the [MoonBit toolchain](https://www.moonbitlang.com/download/).

### Run the Test Suite (Multi-Target)
```bash
moon test
moon test --target js
```

### Run the Built-in CLI Demo
```bash
moon run cmd/main
```

Expected output demonstrates:
1. **Demo 1**: Clean trajectory with `RFC 9110 Section 5.3.2.1` + synthetic `404` failure evidence → **`GO (PASS) 100/100`**
2. **Demo 2**: Faulty trajectory with inverted timestamps, duplicate `call_id`, PII IP/path leaks, truncation, and coaching phrases → **`HOLD (BLOCKED) 0/100`** with line-item diagnostics
3. **Demo 3**: Context-aware redaction turning `203.0.113.42` and `C:\Users\dev\logs` into `[REDACTED_IP]` / `[REDACTED_PATH]` while keeping `RFC 9110 Section 5.3.2.1` and `Chrome/132.0.6793.0` intact.

---

## Library Usage / 作为库调用

```moonbit
let report = @trajectlint.audit_jsonl(jsonl_text)
match report {
  Ok(r) => println(@trajectlint.render_markdown(r))
  Err(e) => println("Parse error: " + e)
}

let safe = @trajectlint.redact_sensitive(raw_log)
```

---

## Project Structure / 项目结构

- `types.mbt` — Core types (`Trajectory`, `Turn`, `ToolCall`, `Finding`, `AuditReport`, `AuditConfig`)
- `timestamp.mbt` — Pure MoonBit RFC 3339 / ISO-8601 timestamp parser with proleptic Gregorian calendar math
- `scanner.mbt` — Context-aware IPv4/path/secret scanner, smart redactor, UTF-8 byte counter, FNV-1a 64-bit fingerprint, and noise detectors
- `parser.mbt` — JSON & multi-line JSONL trajectory parser
- `auditor.mbt` — Rule engine (`R00`–`R07`), rule suppression (`ignored_rules`), 0–100 scoring, and `GO / HOLD` gating
- `stats.mbt` — Dataset telemetry & latency aggregator (`DatasetStats`, `compute_stats`)
- `reporter.mbt` — Non-echoing Markdown & RFC 8259 JSON audit report renderers (`render_markdown`, `render_json`)
- `cmd/main/main.mbt` — Executable 4-scenario verification demo
- `trajectlint_test.mbt` & `privacy_test.mbt` — 47-case multi-target unit, regression, and privacy-invariant test suite (`wasm-gc` + `js`, debug + release)
- `cmd/bridge/bridge.mbt` & `cli.mjs` / `cli.test.mjs` — JS bridge and Node.js CLI with 7 end-to-end integration tests (including UTF-8 BOM stripping, recursive JSON redaction, and conservative uncertain-boundary gating)
- `evaluate.mjs` — Development (17 pos / 17 neg) and holdout (16 pos / 16 neg) redaction benchmark script
- `review/` — Integrated external regression suites (`boundary-23.mjs`, `check-0c2d594.mjs`, `extra-47496d3.mjs`, `new-13.mjs`, `followup-13.mjs`)

### Product Policy & Known Remaining Limitations
- **Space-separated `<Word> <a.b.c.d>` (e.g., `OpenSSL 3.0.2.1`)**: Without an explicit version/section marker (`v`, `version`, `release`, `build`, `Section`, `RFC <num>`, or non-URL `Product/a.b.c.d`), space-separated four-octet numbers are lexically indistinguishable from `host 10.33.0.42` or `from 192.0.2.122`. Rather than maintaining a brittle software-name allowlist, `trajectlint` conservatively flags bare `<Word> <a.b.c.d>` (`R02` in `review/boundary-23.mjs`).
- **Dotted package attributes (`sk-learn.<attr>`)**: Standalone `sk-learn` and path-delimited `sk-learn/docs/intro` are preserved, whereas dotted suffixes like `sk-learn.foo` / `sk-learn.models` are conservatively flagged as potential prefixed credentials (`R03` in `review/boundary-23.mjs`, aligned with `privacy_test.mbt`).
- **Known remaining blind spots**:
  - Double-escaped JSON-inside-JSON strings, base64/hex/URL-encoded secrets, or secrets split across multiple fields/turns.
  - Non-JSON structured formats (YAML, TOML, XML, INI multi-line values) and sensitive values under custom/non-canonical key names not in the sensitive-key list.
  - Bare IPv6 addresses, unquoted multi-word local paths without path separators/extensions, and free-form high-entropy credentials without a known prefix or key/Bearer context.
  - Unclosed JSON outer envelopes whose sensitive key value itself already closed cleanly (e.g. `{"api_key":"ok","other":"unclosed`) do not trigger `R06-UNCERTAIN-BOUNDARY` unless a sensitive key's own value is unclosed/malformed.
  - **Passing tests is not a formal anonymization proof**: Automated suites cover known structural and lexical classes only and cannot guarantee zero leakage on arbitrary unseen inputs; human review remains required before publishing datasets.

## License

Apache-2.0

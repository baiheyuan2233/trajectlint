# TrajectLint

**Pure MoonBit AI Agent Trajectory Linter, Causal Timestamp Verifier, and Context-Aware PII Redaction Auditor**  
纯 MoonBit 实现的 **AI Agent 轨迹数据集质检、因果时序校验与上下文感知隐私脱敏审计引擎**。

[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![Language: MoonBit](https://img.shields.io/badge/Language-MoonBit-purple.svg)](https://www.moonbitlang.com/)

---

## Why TrajectLint? / 为什么做这个项目？

AI labs and agent developers increasingly train and evaluate models on multi-turn **Agent Tool-Use / Fetching Trajectories (JSONL)**. In real production QA, datasets frequently get rejected due to subtle, hard-to-spot structural defects:

1. **Causal Timestamp Inversions (`R01`)**: Batch-fetched data stitched after the fact causes `tool.finished_at > assistant.timestamp` or `tool.started_at < user.timestamp`.
2. **Duplicate `call_id` & Orphan Citations (`R02`)**: Reused call IDs across turns/trajectories or provenance citations pointing to missing calls.
3. **Synthetic Mechanical Intervals (`R03`)**: Scripted datasets exhibiting zero-variance fixed latencies (e.g., every turn taking exactly `4000 ms`).
4. **Silent Truncation, Nav Chrome & Duplicate Bodies (`R04`)**: Hard `[...truncated...]` markers, `Skip to main content` sidebar noise, JS/SPA challenge shells mislabeled as `success`, or identical redirect pages double-counted as unique documents.
5. **Failure Evidence & Task Status Drift (`R05`)**: HTTP `404`/`403` failures lacking sanitized `error_snippet`, or `overall_status: "success"` contradicting listed `unresolved_items`.
6. **PII Leaks vs. Over-Redaction (`R06`)**: Naive IPv4 regexes either leak real client IPs in error logs (`203.0.113.42`) or corrupt technical docs by masking RFC section numbers (`RFC 9110 Section 5.3.2.1`) and browser versions (`Chrome/132.0.6793.0`) as `[REDACTED_IP]`.

**TrajectLint** solves all six problems in **zero-dependency pure MoonBit**, compiling cleanly to `wasm-gc`, `js`, and `native` with deterministic 0–100 QA scoring and `GO / HOLD` release gating.

---

## Rule Matrix / 核心规则矩阵

| Rule ID | Severity | What It Verifies |
| :--- | :---: | :--- |
| `R01-TS-FORMAT` / `R01-TURN-ORDER` / `R01-BEFORE-USER` / `R01-AFTER-ASSISTANT` | **P0** | Strict RFC 3339 / ISO-8601 parsing (UTC + offsets + leap years) and causal order `user <= started_at <= finished_at <= assistant` |
| `R01-CALL-OVERLAP` | **P1** | Overlapping sequential tool call intervals within a turn |
| `R02-DUP-CALL-ID` / `R02-ORPHAN-REF` | **P0** | Cross-dataset global uniqueness of `call_id` and provenance reference integrity |
| `R03-MECHANICAL-INTERVAL` | **P1** | Zero-variance constant assistant response latency across ≥ 3 turns |
| `R04-TRUNCATED` | **P0** | Hard content truncation markers (`[...truncated...]`) |
| `R04-BYTE-MISMATCH` / `R04-TINY-CONTENT` / `R04-NAV-CHROME` / `R04-SPA-SHELL` / `R04-DUP-CONTENT` | **P1** | Exact UTF-8 byte verification, SPA/nav noise detection, and 64-bit FNV-1a body deduplication |
| `R05-EMPTY-ERR-SNIPPET` / `R05-STATUS-CONFLICT` | **P1** | Non-empty sanitized failure snippets and task-level `overall_status` alignment |
| `R06-PII-IP` / `R06-PII-EMAIL` / `R06-PII-PATH` / `R06-SECRET` | **P0** | Context-aware IPv4 & private email leak detection (preserves RFC sections, versions & allowlisted doc domains), local path, Bearer & PEM key detection |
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
1. **Demo 1**: Clean trajectory with `RFC 9110 Section 5.3.2.1` + real `404` failure evidence → **`GO (PASS) 100/100`**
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
- `parser.mbt` — Strict JSON & multi-line JSONL trajectory parser
- `auditor.mbt` — Rule engine (`R01`–`R07`), rule suppression (`ignored_rules`), 0–100 scoring, and `GO / HOLD` gating
- `stats.mbt` — Dataset telemetry & latency aggregator (`DatasetStats`, `compute_stats`)
- `reporter.mbt` — Markdown & RFC 8259 JSON audit report renderers (`render_markdown`, `render_json`)
- `cmd/main/main.mbt` — Executable 4-scenario verification demo
- `trajectlint_test.mbt` — 22-case multi-target unit & integration test suite (`wasm-gc` + `js`)

## License

Apache-2.0

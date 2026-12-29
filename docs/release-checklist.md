# TrajectLint `v0.2.0` Release Rehearsal Checklist

> [!IMPORTANT]
> This checklist stops strictly **before** `moon login` / `moon publish`. Do NOT commit credentials or run `moon publish` from automated agents without explicit maintainer action.

## 1. Pre-Publish Gates (Verified Locally & in Clean Clone)

- [x] `moon check --deny-warn` passes at candidate commit SHA
- [x] `moon fmt` produces zero diff across `*.mbt`
- [x] `moon test` passes on all 6 WASM/JS targets (`wasm-gc`, `js`, `wasm` × debug & `--release`) — **69/69**
- [x] Ubuntu Native CI (`native-ubuntu` job in GitHub Actions) passes `moon test --target native` and `moon test --target native --release`
- [x] `node --test cli.test.mjs` passes — **11/11**
- [x] `node scripts/verify_external.mjs` passes — **13/13** (8 review suites **106/108**, only declared `R02`/`R03`, 0 residual, 0 echo)
- [x] Default real-org email exemption fix verified: `review-6367f79/policy.mjs` reports `ietf.org` and `w3.org` as `before=HOLD`, `after=GO`, `retained=false`; only RFC 2606 example domains (`example.com`, `example.org`, `example.net`) preserved by default
- [x] `node scripts/demo_60s.mjs` passes (explicitly scoped to local `trajectlint` redact & step list)
- [x] `integration/consumer` passes 5/5 on `js` and `wasm-gc`
- [x] `integration/demo_60s` (genuine 3-library `moon_scrub` + `mooneval` + `trajectlint`) passes on `js` and `wasm-gc`
- [x] `integration/moon_trace` passes **76/76** tests + `cmd/main` on `js` and `wasm-gc`
- [x] `integration/openhands` passes **76/76** tests + `cmd/main` on `js` and `wasm-gc`
- [x] `node scripts/verify_moon_trace_cases.mjs` (**24/24**), `node scripts/verify_pair_cases.mjs` (**20/20**), `node scripts/verify_openhands_cases.mjs` (**14/14**), `node scripts/verify_stream_equivalence.mjs` (**5/5**), `node scripts/verify_stream_diff.mjs` (**18 fixed + 120 seeded + 20 reversed + 2,100 truncation**), `node scripts/verify_cli_contracts.mjs` (**15×2 schema + framing + 8 sidecar**), `node scripts/verify_openhands_review.mjs` (**12/12**), `node scripts/verify_cli_bundle.mjs` (**9/9**) pass
- [x] `node scripts/run_moon_trace_eval.mjs`, `node scripts/verify_eval_pipeline.mjs`, and `node scripts/eval_pipeline.mjs` pass (Groups A/B/C/D reported separately; zero hardcoded residual/echo counts)
- [x] `node scripts/demo_60s_real_world.mjs` passes (real OpenHands Group C aggregate coverage + synthetic paired Trace+Sidecar controls)
- [x] `node scripts/verify_package.mjs` passes (includes per-file SHA256 verification against working tree; `integration/moon_trace` and `integration/openhands` are NOT inside the core archive):
  - Includes required files: `moon.mod`, `LICENSE`, `README.md`, `*.mbt`, `cmd/bridge/bridge.mbt`, `cmd/main/main.mbt`
  - Excludes forbidden files: `integration/`, `moon.work`, `review/`, `scripts/`, `docs/`, `cli.mjs`, `cli.test.mjs`, `evaluate.mjs`, `AGENTS.md`, `HACKATHON.md`, `.git/`
  - Standalone unpacked directory outside `moon.work` passes `moon check --deny-warn`, `moon test --target wasm-gc`, `moon test --target js`

## 2. Package Metadata Verification

- **Package Name**: `baiheyuan2233/trajectlint`
- **Version**: `0.2.0`
- **License**: `Apache-2.0` (matches `LICENSE` and `moon.mod`)
- **Repository**: `https://github.com/baiheyuan2233/trajectlint`
- **External Dependencies in Root `moon.mod`**: **None** (zero-dependency core library)
- **Registry Check**: `moon view baiheyuan2233/trajectlint` returned `404` (name/version `0.2.0` available)
- **Login Check**: `moon whoami` returned `Not logged in`

## 3. Manual Maintainer Publish Steps (Run Yourself Only After Sign-Off)

```sh
# 1. Verify account & package availability
moon login
moon whoami
moon view baiheyuan2233/trajectlint

# 2. Final dry-run / publish from clean checkout of the approved SHA
moon package --list
moon publish

# 3. Post-publish clean-directory install verification (NO moon.work!)
mkdir /tmp/tl-install-check && cd /tmp/tl-install-check
moon new
moon add baiheyuan2233/trajectlint@0.2.0
moon check --deny-warn
```

## 4. Honest Disclosures / Known Gaps

- Windows Native target is **not verified locally** (no MSVC installed; MoonBit Windows runtime requires MSVC, MinGW fails with `#error "Currently only MSVC is supported on Windows"`). Linux Native is covered via GitHub Actions `native-ubuntu`.
- Evaluation **Group C** (`OpenHands/openhands-feedback`, MIT, `facf45600d625510b98222ec584a8c9ac59272a2`, registered in `docs/openhands-review-manifest.json`, **zero raw data committed**):
  - Window `train 0..31`: 32 rows, 1,902 events, `136` changed strings at 6 MiB, blank **61-item** sheet (`docs/openhands-review-sheet-61.csv`).
  - Window `train 32..63`: 32 public rows (0 excluded), 2,305 events, `162` changed items at 6 MiB, blank **67-item** sheet (`docs/openhands-review-sheet-67.csv`).
  - Combined **128** blank items + 120-item planned unchanged-field negative sample; `confirmed_n = 0`, formal `precision = null`, `recall = null`.
  - 64-bit Windows `get_python_max_rss_kib()` ctypes signature fixed (`31,376 KiB` verified locally).
- Evaluation **Group D** (independent third-party maintainer adoption) is currently **`0`**.
- **Stage B Streaming 10k Benchmark** (10,000 rows / 60,000 calls / 60,000 citations / 28.37 MB JSONL, `js-release-bridge`):
  - `full` (4-pair `AB,BA,AB,BA` median): **`2,919.14 ms`**, **`449,500 KiB`** RSS.
  - `B1 byte:65536` (4-pair median): **`3,710.16 ms` (+27.10%, bimodal `2,841.84..3,718.49`)**, **`325,876 KiB` (-27.50%; min `259,104 KiB` = -42.36%)** — meets RSS target; median time misses `+10%` due to bimodal V8/hash-seed jump.
  - `B2 b2-twopass` (single-process 1+3 runs, incl. Pass-1 I/O & scan): **`3,198.35 ms` (+9.56%, spread `33.52 ms`)**, **`350,776 KiB` (-21.96%)** — meets both thresholds on single-process sample; B1 remains default for non-replayable stdin.
  - Fair `cli-bench.mjs` (identical `validateRow` contract, no `structuredClone`/redact on read-only): `full` **`3,961 ms / 340,248 KiB`** vs `stream` **`5,276 ms (+33.20%) / 236,980 KiB (-30.35%)`**.
- **Historical CRLF/LF Archive Note**: Prior to `.gitattributes` unification, `c282820` produced different `.zip` bytes between default Windows CRLF clones (`81,901 B`) and `core.autocrlf=false` LF clones (`81,854 B`); normalized LF contents matched. `.gitattributes` + `verify_package.mjs` zero-CRLF/double-pack assertions eliminate this going forward.
- **Archive Distinction**: `_build/publish/baiheyuan2233-trajectlint-0.2.0.zip` is the pure MoonBit library package (Mooncakes candidate, zero external deps). `_build/publish/trajectlint-cli-0.2.0.zip` is a separate standalone offline CLI archive (**NOT** in Mooncakes).
- `guo-dong-123/moon-trace@0.1.3` upstream fails on `moon 0.1.20261218` (`Error [4015]`); `integration/moon_trace/fixtures/batch.jsonl` is Group A (real format on synthetic input, NOT production logs).

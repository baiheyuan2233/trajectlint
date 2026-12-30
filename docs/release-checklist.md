> **Published 2026-12-30.** See the [0.2.0 release record](release-0.2.0.md) for the registered checksum and clean install. The checks below document the historical pre-release state. Do not republish this version.

# TrajectLint `v0.2.0` Release Rehearsal Checklist

> [!IMPORTANT]
> This checklist stops strictly **before** `moon login` / `moon publish`. Do NOT commit credentials or run `moon publish` from automated agents without explicit maintainer action.

## 1. Pre-Publish Gates (Verified Locally & in Clean Clone)

- [x] `moon check --deny-warn` passes at candidate commit SHA
- [x] `moon fmt` produces zero diff across `*.mbt`
- [x] `moon test` passes on all 6 WASM/JS targets (`wasm-gc`, `js`, `wasm` × debug & `--release`) — **75/75**; adapters `moon_trace` & `openhands` **84/84** each
- [x] Paired & cross-adapter duplicate-key / sidecar full-schema & privacy hardening verified: `verify_paired_and_adapters` **104** table checks (source + unpacked bundle, incl. all 18 `fields.mjs` cases) + **200** seeded fuzz objects (`0` false GO, `0` echo); all 6 `fields.mjs` privacy leaks & all 7 `paired.mjs` bugs closed; `sidecar_privacy_verdict` & `pairing_verdict` cleanly separated
- [x] CI topology decoupled cleanly: independent `canonical-cli-build` Linux job feeds `cli-bundle-node-matrix` (`needs: canonical-cli-build`), and final `release-gate` strictly requires `check` (incl. macOS), `canonical-cli-build`, `cli-bundle-node-matrix` (6/6), and `native-ubuntu`
- [x] Concurrency, evidence & scale gates verified: `verify_worker_isolation` **4 × 20 × 8 × 2 = 1,280 checks**, `interleave.mjs` **480/480**, `verify_scale_curve_gate` **13 faults + 4 oracle**, `verify_acceptance_generator` **36/36** (closes all 7 `counts.py` defects: non-negative safe ints, archive `size_bytes`, worker product math, nested demo assertions), `verify_evidence_index` (**8** negative self-tests, generated via `scripts/generate_evidence_index.mjs`)
- [x] True-overlap dual-tool async demo & native consumer verified: `demo_live_async_producer` (pure MoonBit engine + JS Promise start-barrier scheduler, `overlap_verified: true`, outside-repo CJK+spaces dir, `independent_third_party_adoption: 0`), `verify_native_producer_consumer` **10/10** (`js` & `wasm-gc`)
- [x] Single-command release candidate (`node scripts/run_release_candidate.mjs`) & offline rehearsal (`node scripts/release_rehearsal.mjs`, real smoke consumer + removed-dep negative control, `registry_install: "not_run"`) verified across **25** required suites; CI uploads `acceptance-manifest-empty-proof-${{ matrix.os }}`, `acceptance-evidence-${{ matrix.os }}` (incl. `.files.json`), and `trajectlint-cli-canonical` (see [`docs/evidence-index.md`](evidence-index.md))
- [x] CI multi-Node patch matrix added: `ubuntu-latest` & `windows-latest` × `20.19.5` / `22.22.2` / `24.22.2` (pinned tested versions only)
- [x] Ubuntu Native CI (`native-ubuntu` job in GitHub Actions) passes `moon test --target native` and `moon test --target native --release`
- [x] `node --test cli.test.mjs` passes — **11/11**
- [x] `node scripts/verify_external.mjs` passes — **13/13** (8 review suites **106/108**, only declared `R02`/`R03`, 0 residual, 0 echo)
- [x] Default real-org email exemption fix verified: `review-6367f79/policy.mjs` reports `ietf.org` and `w3.org` as `before=HOLD`, `after=GO`, `retained=false`; only RFC 2606 example domains (`example.com`, `example.org`, `example.net`) preserved by default
- [x] `node scripts/demo_60s.mjs` passes (explicitly scoped to local `trajectlint` redact & step list)
- [x] `integration/consumer` passes 5/5 on `js` and `wasm-gc` (`pkg.generated.mbti` tracked in git)
- [x] `integration/demo_60s` (genuine 3-library `moon_scrub` + `mooneval` + `trajectlint`) passes on `js` and `wasm-gc`
- [x] `integration/moon_trace` passes **76/76** tests + `cmd/main` on `js` and `wasm-gc`
- [x] `integration/openhands` passes **76/76** tests + `cmd/main` on `js` and `wasm-gc`
- [x] `node scripts/verify_moon_trace_cases.mjs` (**24/24**), `node scripts/verify_pair_cases.mjs` (**20/20**), `node scripts/verify_openhands_cases.mjs` (**14/14**), `node scripts/verify_stream_equivalence.mjs` (**5/5**), `node scripts/verify_stream_diff.mjs` (**18 fixed + 120 seeded + 20 reversed + 2,100 truncation**), `node scripts/verify_b2_diff.mjs` (**18×5 + 4 dup-key + 6 snapshot tamper + 2,100 trunc + 120 seeded + 20 reversed**), `node scripts/verify_cli_contracts.mjs` (**15×2 schema + framing + 8 sidecar**), `node scripts/verify_openhands_review.mjs` (**18/18**, incl. 120 negative sample isolation), `node scripts/verify_cli_bundle.mjs` (**36 matrix across CJS/ESM/none + 5 tamper**), `node examples/consumer_ci/run_ci_check.mjs`, `node scripts/verify_standalone_mbt_consumer.mjs` (`js` & `wasm-gc` `GO,HOLD,ERR` via temp `moon.work`), and `node scripts/demo_controlled_comparison.mjs` pass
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
  - Combined **128** blank hit-sample items (`docs/openhands-review-sheet-61.csv` + `docs/openhands-review-sheet-67.csv`) + **120** sampled blank unchanged-field negative items (`docs/openhands-negative-sample-120.csv` & `docs/openhands-negative-manifest.json`, 60 per window, proportional largest-remainder allocation; zero raw text/content hashes stored; note: small high-size strata `16..160KiB` and `>160KiB` received `sample_n=0` under proportional allocation); `confirmed_n = 0`, formal `precision = null`, `formal_fn_rate = null`, `recall = null`.
  - 64-bit Windows `get_python_max_rss_kib()` ctypes signature fixed (`31,376 KiB` verified locally).
- Evaluation **Group D** (independent third-party maintainer adoption) is currently **`0`**.
- **Stage C 4-Pair Balanced 10k Benchmark** (`ABC,CBA,ACB,BCA`, 10,000 rows / 60,000 calls / 60,000 citations / 28,370,029 B, SHA-256 `a5de35178fc67a94f513dcfed3a50aa56831fe5b66f19b75e7c464ad344960a4`, `js-release-bridge`):
  - `A: full` (std median): **`1,527.52 ms`** (down `-49.36%` from pre-opt `3,016.24 ms`), **`616,024 KiB`** RSS.
  - `B: B1 byte:65536` (std median): **`1,420.53 ms` (`-7.00%`)**, **`282,444 KiB` (`-54.15%`)** — **`4/4` pairs pass**.
  - `C: b2-stream` (std median): **`1,631.56 ms` (`+6.81%`)**, **`271,384 KiB` (`-55.95%`)** — **`4/4` pairs pass**.
  - Real spawned-`node` CLI (5 cold spawns, `PeakWorkingSet64`): repo `full` `2,678.39 ms / 340,604 KiB` vs `stream` `2,656.28 ms (-0.83%) / 238,260 KiB (-30.05%)`; unpacked bundle `full` `2,717.33 ms / 341,844 KiB` vs `stream` `2,615.97 ms (-3.73%) / 237,284 KiB (-30.59%)`.
  - B1 bimodal diagnostic (4 runs/config): `--hash-seed=11` `1,643..1,722 ms`, `--hash-seed=22` `1,650..1,702 ms`, `--no-concurrent-recompilation` `1,984..2,031 ms` (no bimodal split observed post-opt).
- **Historical CRLF/LF Archive Note**: Prior to `.gitattributes` unification, `c282820` produced different `.zip` bytes between default Windows CRLF clones (`81,901 B`) and `core.autocrlf=false` LF clones (`81,854 B`); normalized LF contents matched. `.gitattributes` + `verify_package.mjs` zero-CRLF/double-pack assertions eliminate this going forward.
- **Archive Distinction**: `_build/publish/baiheyuan2233-trajectlint-0.2.0.zip` is the pure MoonBit library package (Mooncakes candidate, zero external deps). `_build/publish/trajectlint-cli-0.2.0.zip` (`295,677 B`, 9 files, `.mjs` bridges + `"type":"module"` `package.json`, SHA-256 recorded in clean clone summary) is a separate standalone offline CLI archive (**NOT** in Mooncakes).
- `guo-dong-123/moon-trace@0.1.3` upstream fails on `moon 0.1.20261218` (`Error [4015]`); `integration/moon_trace/fixtures/batch.jsonl` is Group A (real format on synthetic input, NOT production logs).

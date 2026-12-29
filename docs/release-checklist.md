# TrajectLint `v0.2.0` Release Rehearsal Checklist

> [!IMPORTANT]
> This checklist stops strictly **before** `moon login` / `moon publish`. Do NOT commit credentials or run `moon publish` from automated agents without explicit maintainer action.

## 1. Pre-Publish Gates (Verified Locally & in Clean Clone)

- [ ] `moon check --deny-warn` passes at candidate commit SHA
- [ ] `moon fmt` produces zero diff across `*.mbt`
- [ ] `moon test` passes on all 6 WASM/JS targets (`wasm-gc`, `js`, `wasm` × debug & `--release`) — **65/65**
- [ ] Ubuntu Native CI (`native-ubuntu` job in GitHub Actions) passes `moon test --target native` and `moon test --target native --release`
- [ ] `node --test cli.test.mjs` passes — **11/11**
- [ ] `node scripts/verify_external.mjs` passes — **13/13** (8 review suites **106/108**, only declared `R02`/`R03`, 0 residual, 0 echo)
- [ ] Default real-org email exemption fix verified: `review-6367f79/policy.mjs` reports `ietf.org` and `w3.org` as `before=HOLD`, `after=GO`, `retained=false`; only RFC 2606 example domains (`example.com`, `example.org`, `example.net`) preserved by default
- [ ] `node scripts/demo_60s.mjs` passes (explicitly scoped to local `trajectlint` redact & step list)
- [ ] `integration/consumer` passes 5/5 on `js` and `wasm-gc`
- [ ] `integration/demo_60s` (genuine 3-library `moon_scrub` + `mooneval` + `trajectlint`) passes on `js` and `wasm-gc`
- [ ] `integration/moon_trace` passes **69/69** tests + `cmd/main` on `js` and `wasm-gc`
- [ ] `node scripts/run_moon_trace_eval.mjs` and `node scripts/eval_pipeline.mjs` pass (Groups A/B/C/D reported separately)
- [ ] `node scripts/verify_package.mjs` passes:
  - Includes required files: `moon.mod`, `LICENSE`, `README.md`, `*.mbt`, `cmd/bridge/bridge.mbt`, `cmd/main/main.mbt`
  - Excludes forbidden files: `integration/`, `moon.work`, `review/`, `scripts/`, `docs/`, `cli.mjs`, `cli.test.mjs`, `evaluate.mjs`, `AGENTS.md`, `HACKATHON.md`, `.git/`
  - Standalone unpacked directory outside `moon.work` passes `moon check --deny-warn`, `moon test --target wasm-gc`, `moon test --target js`
  - Current archive: `_build/publish/baiheyuan2233-trajectlint-0.2.0.zip` (`72,757` bytes, 28 files; SHA256 refreshed on final clean-clone verification)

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
- Evaluation **Group C** (publicly licensed real agent traces) is currently `0` bundled (`--external-jsonl <path>` supported offline).
- Evaluation **Group D** (independent third-party maintainer adoption) is currently `0`.
- `guo-dong-123/moon-trace@0.1.3` upstream fails on `moon 0.1.20261218` (`Error [4015]`); `integration/moon_trace/fixtures/batch.jsonl` is Group A (real format on synthetic input, NOT production logs).

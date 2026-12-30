# External Open-Source Agent Integration: The-Pocket/PocketFlow (MIT)

## Provenance & Honest Classification

- **Upstream URL**: <https://github.com/The-Pocket/PocketFlow>
- **Pinned Commit SHA**: `f74d023f93607b8c3268133339a5e532a949898c`
- **License**: `MIT` (verbatim copy in [upstream/LICENSE](upstream/LICENSE))
- **Integration Classification**: `maintainer_instrumented_external_oss_example`
  - **NOT** format-compatibility-only (actually executes PocketFlow `AsyncFlow` and emits live recorded traces).
  - **NOT** independent third-party adoption (`independent_third_party_adoption: 0`).
  - Instrumented locally by TrajectLint maintainers. No outbound messages, no upstream PRs, and no raw logs committed.

## Anti-Fabrication Guarantees

- `trajectlint_recorder.py` uses a monotonic `perf_counter_ns` clock anchored once to UTC.
- Missing `delivered_at` and missing `citations` are **omitted** and NEVER backfilled.
- Running with `--policy missing_metadata` yields `HOLD` with `R08-UNVERIFIABLE-EVIDENCE`.

## Files

- `upstream/pocketflow/__init__.py` — verbatim upstream PocketFlow core pinned at `f74d023f93607b8c3268133339a5e532a949898c`.
- `upstream/LICENSE` — verbatim upstream MIT license.
- `UPSTREAM_METADATA.json` — pinned URL, SHA, license, and SHA-256 checksums.
- `trajectlint_recorder.py` — minimal Python recorder SDK.
- `agent_baseline.py` — uninstrumented offline dual-tool PocketFlow `AsyncFlow` (exhibits premature-answer race).
- `agent_instrumented.py` — patched agent with `TrajectLintRecorder` and configurable wait policies.
- `patches/trajectlint_recorder_and_wait_policy.patch` — exact unified diff from `agent_baseline.py` to `agent_instrumented.py`.

## One-Command Reproduction

From repository root (after `moon build --target js --release` and `moon build --target wasm-gc --release`):

```sh
node scripts/verify_external_pocketflow.mjs
```

This verifies upstream SHA-256 digests, verifies clean patch application (`git apply --check`), runs the real PocketFlow `AsyncFlow` across `missing_metadata`, `unfixed_no_wait`, `wait_first_280ms`, `fixed_wait_500ms`, and `wait_all_required`, checks JS/WasmGC parity, and writes anonymized aggregate results to `_build/eval/external_pocketflow_e2e.json`.

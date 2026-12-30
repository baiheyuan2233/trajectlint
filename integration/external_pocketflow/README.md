# External Open-Source Agent Integration: The-Pocket/PocketFlow (MIT)

## Provenance & Honest Classification

- **Upstream URL**: <https://github.com/The-Pocket/PocketFlow>
- **Pinned Commit SHA**: `f74d023f93607b8c3268133339a5e532a949898c`
- **License**: `MIT` (verbatim copy in [upstream/LICENSE](upstream/LICENSE))
- **Integration Classification**: `maintainer_instrumented_external_oss_example`
  - **NOT** format-compatibility-only (executes PocketFlow `AsyncFlow` and emits live recorded traces).
  - **NOT** independent third-party adoption (`independent_third_party_adoption: 0`).
  - No outbound messages, no upstream PRs, and no raw logs committed.

## Delivered vs Cited vs Used (Decision-Snapshot Architecture)

1. **Delivered**: an async tool reached the consumer inbox (`delivered_inbox`) with `status == "success"` and `delivered_at <= answer_at`.
2. **Cited**: the assistant turn declared explicit `citations` pointing to those `call_id`s (checked by TrajectLint `R08` strict audit).
3. **Used**: at the decision point, `AnswerDualToolNode` freezes an immutable `decision_snapshot` from `delivered_inbox` and generates the answer text, `asserted_claims`, and `citations` **strictly from that snapshot**.
   - Missing or failed tools are explicitly deferred (never guessed or backfilled from `SYNTHETIC_CATALOG`).
   - Subsequent `asyncio.gather` ONLY logs remaining tool calls for audit completeness and never mutates the already-frozen answer or citations.
   - `unfixed_no_wait` is preserved strictly as an explicit **fault injection** control (answers statically before delivery).
   - `missing_metadata` omits `delivered_at` and `citations` (`HOLD` + `R08-UNVERIFIABLE-EVIDENCE`).

`field_consistency.py` is a **demo-scoped deterministic structured field checker** (`item_id`, `stock_status`, `stock_units`, `currency`, `price_amount`) — NOT general natural-language fact-checking.

## Files

- `upstream/pocketflow/__init__.py` — verbatim upstream PocketFlow core pinned at `f74d023f93607b8c3268133339a5e532a949898c`.
- `upstream/LICENSE` — verbatim upstream MIT license.
- `UPSTREAM_METADATA.json` — pinned URL, SHA, license, and SHA-256 checksums (upstream + patch).
- `trajectlint_recorder.py` — minimal Python recorder SDK (monotonic UTC, zero fabrication).
- `agent_baseline.py` — uninstrumented offline dual-tool PocketFlow `AsyncFlow` baseline.
- `agent_instrumented.py` — patched agent with `TrajectLintRecorder`, decision-time `decision_snapshot`, and wait policies.
- `field_consistency.py` — deterministic structured field-consistency checker (demo-scoped).
- `test_decision_snapshot.py` — paired sensitivity/invariance, edge-case, atomic-bundle, and fixed-seed blind tests.
- `patches/trajectlint_recorder_and_wait_policy.patch` — exact unified diff from `agent_baseline.py` to `agent_instrumented.py`.

## One-Command Reproduction

From repository root (after `moon build --target js --release` and `moon build --target wasm-gc --release`):

```sh
node scripts/verify_external_pocketflow.mjs
node scripts/demo_pocketflow_decision_tradeoff.mjs
```

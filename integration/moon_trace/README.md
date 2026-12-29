# Moon Trace Offline Adapter (`integration/moon_trace`)

Pure MoonBit offline adapter for [`guo-dong-123/moon-trace@0.1.3`](https://github.com/guo-dong-123/moon-trace) (MIT License) JSON/JSONL exports. Linked locally via `integration/moon.work` so root `trajectlint/moon.mod` remains zero-dependency.

## Upstream Compatibility Note

- Upstream `guo-dong-123/moon-trace@0.1.3` targets `.moonbit-version = 0.10.14+7d59c7ec9`.
- On `moon 0.1.20261218`, upstream fails compilation with `Error [4015]` (`Type Int64 / Double / String / Map / Array has no method to_json` in `src/trace/json.mbt`; see `review-6367f79/upstream-js.txt`).
- No global `~/.moon` cache or upstream repository files are modified here.

## Fixture Provenance (`fixtures/batch.jsonl`)

- **Evaluation Group**: **Group A — Real Library Format on Synthetic Input** (NOT production logs).
- **Origin**: Exported by Codex in an isolated local compatibility build of `moon-trace@0.1.3` (32 fresh JS processes, synthetic input).
- **Size**: `30,176` bytes (LF-normalized git checkout; original Windows CRLF export `30,208` bytes), `32` lines (`32` traces, `64` spans).
- **SHA256 (LF)**: `89aa89d048c2caa012556d7c663aee86bf8431a4c06d72555c3213ea47fe2ff0`
- **SHA256 (original Windows CRLF)**: `e64dc4031a9198f650f635f36cba52f304d4fb3935c3b7298c964dcc518cb153`
- **Observed Baseline Properties**:
  - `32` unique `trace_id`s, only `2` local `span_id`s (`span_1`, `span_2`) reused across traces -> `0` false `R02-DUP-CALL-ID` errors via scoped projection `(traj_idx, trace_id, span_id)`.
  - `32` input IPv4 leaks (`192.0.2.45`), `32` RFC 2606 example emails observed (`review@example.org`, transparently reported without misclassifying as private leaks).
  - Exact `root.end_time_ms - trace.end_time_ms` distribution: `28` traces with `+1 ms`, `4` traces with `0 ms` (preserved without inflating thresholds).
  - Answer-level Evidence Provenance: **`unavailable` (`not_applicable = true`)** — raw Moon Trace exports lack `user`/`assistant` turns, explicit `citations`, and `delivered_at`, so citations are never fabricated from `parent_id` or `output`.

## Run

From the repository root:

```sh
cd integration/moon_trace
moon check --deny-warn
moon test --target js
moon test --target wasm-gc
moon build --target js
moon run cmd/main --target js
moon run cmd/main --target wasm-gc
cd ../..
node scripts/run_moon_trace_eval.mjs
```

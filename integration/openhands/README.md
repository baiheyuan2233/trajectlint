# OpenHands Feedback Read-Only Adapter (`integration/openhands`)

Pure MoonBit read-only adapter for [`OpenHands/openhands-feedback`](https://huggingface.co/datasets/OpenHands/openhands-feedback/blob/main/README.md) (All Hands AI / OpenHands, MIT License, frozen revision `facf45600d625510b98222ec584a8c9ac59272a2`).

- **Zero raw data committed**: CI and tests use only `fixtures/synthetic_oh.jsonl`.
- **Root `trajectlint/moon.mod` remains zero-dependency** (linked via `integration/moon.work`).
- **Untrusted text only**: never executes any code, command, or URL from trajectories.
- **Honest boundaries**: `observation` is never treated as `user`; feedback labels are never treated as privacy ground truth; missing `with_timezone` / `with_citations` / `with_delivery` yields `answer_provenance = "unavailable"`; suspected encoded/base64 blobs are marked `suspected_encoded_not_decoded` and never claimed decoded.

## Run

```sh
# Offline adapter unit tests & demo (no network)
cd integration/openhands
moon check --deny-warn
moon test --target js
moon test --target wasm-gc
moon build --target js
moon build --target js --release
moon run cmd/main --target js
moon run cmd/main --target wasm-gc

# Optional anonymous live fetch (in-memory pipe; NEVER writes raw data to repo!)
cd ../..
python scripts/fetch_openhands_window.py
```

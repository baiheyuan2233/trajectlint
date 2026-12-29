# Three-Library Consumer Integration Demo

This standalone MoonBit consumer module demonstrates combining three libraries in a single release gate for Agent evaluation trajectories:

1. **`123123213weqw/moon_scrub@0.5.2`** (external Mooncakes dependency) — body content PII redaction and cleanliness check (`redact` + `verify_clean`).
2. **`moonbitstack/mooneval@0.2.2`** (external Mooncakes dependency) — expected tool-name sequence verification (`traj.failed_step`).
3. **`baiheyuan2233/trajectlint@0.2.0`** (linked to repository root `..` via `integration/moon.work`) — causal timestamp ordering (`R01-AFTER-ASSISTANT`) and call-reference integrity (`R02-ORPHAN-REF`).

No third-party source code is vendored in this repository, and root `trajectlint/moon.mod` remains zero-dependency.

## Run

From this repository root (requires MoonBit toolchain and network access on first fetch of Mooncakes dependencies):

```sh
cd integration/consumer
moon check --target js --deny-warn
moon run . --target js
moon run . --target wasm-gc
```

## Synthetic Scenarios

| Case | `moon_scrub` clean | `mooneval` expected step | `trajectlint` verdict | Combined release |
| --- | :---: | :---: | --- | :---: |
| `valid` | `true` | `true` | `GO` | `true` |
| `late` | `true` | `true` | `HOLD` (`R01-AFTER-ASSISTANT`) | `false` |
| `missing` | `true` | `true` | `HOLD` (`R02-ORPHAN-REF`) | `false` |
| `wrong_step` | `true` | `false` | `GO` | `false` |
| `both` | `true` | `true` | `HOLD` (`R01-AFTER-ASSISTANT,R02-ORPHAN-REF`) | `false` |

Every expectation is asserted inside `consumer/main.mbt` and aborts on mismatch.

## Honest Disclosures

- **Local workspace link**: `integration/moon.work` binds `..` directly so CI validates the live commit. This does **not** prove `baiheyuan2233/trajectlint` is published on Mooncakes. After publication, a clean directory without `moon.work` should test `moon add baiheyuan2233/trajectlint@0.2.0`.
- **Synthetic fixtures**: The five scenarios are deterministic unit/integration controls, not an accuracy benchmark or third-party adoption claim.
- **Scoped checks**: In this demo, `moon_scrub` runs only on the tool body text and `mooneval` checks only the tool-name sequence; other APIs of those libraries are not compared.
- **Origin & license**: External dependencies come from [yyqdbngt/moon-scrub](https://github.com/yyqdbngt/moon-scrub) and [moonbitstack/mooneval](https://github.com/moonbitstack/mooneval) under their respective licenses on Mooncakes.

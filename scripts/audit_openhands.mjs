import {existsSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {performance} from 'node:perf_hooks'

// Offline read-only OpenHands Feedback scanner powered by pure MoonBit `integration/openhands`.
// Reads JSON array or JSONL from stdin (or `--file <path>`), NEVER executes content, NEVER writes raw data.

const args = process.argv.slice(2)
const maxIdx = args.indexOf('--max-field-bytes')
const maxFieldBytes = maxIdx !== -1 ? Number(args[maxIdx + 1]) : 6291456
if (!Number.isSafeInteger(maxFieldBytes) || maxFieldBytes <= 0) {
  throw new Error('invalid --max-field-bytes')
}

const relBridge = resolve('integration/_build/js/release/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js')
const dbgBridge = resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js')
const bridgePath = existsSync(relBridge) ? relBridge : dbgBridge
const {audit_openhands_jsonl} = await import(pathToFileURL(bridgePath))

const fileIdx = args.indexOf('--file')
const raw = fileIdx !== -1 ? readFileSync(args[fileIdx + 1], 'utf8') : readFileSync(0, 'utf8')

const t0 = performance.now()
const out = audit_openhands_jsonl(raw, maxFieldBytes)
const t1 = performance.now()
if (!out) {
  console.error(JSON.stringify({error: 'openhands_audit_rejected_input'}))
  process.exit(1)
}
const report = JSON.parse(out)
console.log(JSON.stringify({
  bridge: existsSync(relBridge) ? 'js-release' : 'js-debug',
  elapsed_ms: Number((t1 - t0).toFixed(2)),
  maxRSS_KiB: process.resourceUsage().maxRSS,
  ...report,
}))

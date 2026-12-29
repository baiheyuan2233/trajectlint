import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Automated assertions for all 14 `review-0e21410/ohprobe.mjs` boundary cases.

const {audit_openhands_jsonl: audit} = await import(
  pathToFileURL(resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js')),
)

const field = 'SyntheticValue009'
const addr = 'fixture@audit.invalid'
const failures = []
const results = []
const must = (cond, msg) => { if (!cond) throw new Error(msg) }

const cases = [
  ['baseline', [{content: 'ok'}], 6291456, r => must(r.privacy_verdict === 'GO' && r.changed === 0 && r.scanned === 1 && !r.incomplete, 'baseline')],
  ['no-events', [], 6291456, r => must(r.privacy_verdict !== 'GO' && r.unauditable === true && r.incomplete === true, 'no-events')],
  ['no-fields', [{}], 6291456, r => must(r.privacy_verdict !== 'GO' && r.unauditable === true && r.incomplete === true, 'no-fields')],
  ['unknown-field', [{custom: addr}], 6291456, r => must(r.privacy_verdict === 'HOLD' && r.unknown_extension_fields === 1 && r.incomplete === true && r.changed >= 1, 'unknown-field')],
  ['key-contains-email', [{extras: {[addr]: 'ok'}}], 6291456, r => must(r.privacy_verdict === 'HOLD' && r.key_name_hits === 1 && r.changed === 1, 'key-contains-email')],
  ['email-value', [{extras: {user: addr}}], 6291456, r => must(r.privacy_verdict === 'HOLD' && r.changed === 1, 'email-value')],
  ['flat-key', [{extras: {api_key: field}}], 6291456, r => must(r.privacy_verdict === 'HOLD' && r.changed === 1 && r.kv_secret_hits === 1, 'flat-key')],
  ['pair-limit', [{extras: {api_key: field}}], 20, r => must(r.privacy_verdict === 'HOLD' && r.changed === 1 && r.kv_secret_hits === 1, 'pair-limit')],
  ['nested-key', [{extras: {object: {api_key: field}}}], 6291456, r => must(r.privacy_verdict === 'HOLD' && r.scanned === 1 && r.changed === 1 && r.kv_secret_hits === 1, 'nested-key must not double count')],
  ['secret-string', [{content: `api_key=${field}`}], 6291456, r => must(r.privacy_verdict === 'HOLD' && r.changed === 1, 'secret-string')],
  ['two-citation-forms', [{citations: [1], cited_call_ids: ['id']}], 6291456, r => must(r.with_citations === 1, 'two-citation-forms must count 1 event')],
  ['16k-pair', [{extras: {api_key: 'A'.repeat(16380)}}], 16384, r => must(r.privacy_verdict === 'HOLD' && r.changed === 1 && r.kv_secret_hits === 1, '16k-pair')],
  ['16k-control', [{extras: {api_key: 'A'.repeat(16340)}}], 16384, r => must(r.privacy_verdict === 'HOLD' && r.changed === 1 && r.kv_secret_hits === 1, '16k-control')],
  ['over-limit', [{content: 'a'.repeat(25)}], 20, r => must(r.privacy_verdict === 'HOLD' && r.incomplete === true && r.skipped_large === 1, 'over-limit')],
]

for (const [name, trajectory, limit, fn] of cases) {
  const out = audit(JSON.stringify({trajectory}), limit)
  const r = out ? JSON.parse(out) : {}
  const echo = out.includes(field) || out.includes(addr)
  let ok = false, err = null
  try {
    must(!echo, 'echo detected')
    fn(r)
    ok = true
  } catch (e) {
    err = e.message
  }
  results.push({name, ok, verdict: r.privacy_verdict, changed: r.changed, scanned: r.scanned, kv: r.kv_secret_hits, key: r.key_name_hits, incomplete: r.incomplete, with_citations: r.with_citations, echo, err})
  if (!ok) failures.push({name, err})
}

console.log(JSON.stringify({ok: failures.length === 0, total: results.length, failed: failures.length, failures, results}, null, 2))
if (failures.length > 0) process.exit(1)

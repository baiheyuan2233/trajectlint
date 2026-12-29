import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Automated assertion harness converting all 18 `review-fc266b7/mt.mjs` probes
// plus 6 real Trace+Sidecar pairing controls into strict pass/fail checks.

const {audit_moon_trace, audit_moon_trace_paired} = await import(
  pathToFileURL(
    resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js'),
  )
)

const base = JSON.parse(readFileSync('integration/moon_trace/fixtures/batch.jsonl', 'utf8').split(/\r?\n/)[0])
base.spans.span_2.input = 'clean'
base.end_time_ms = base.spans.span_1.end_time_ms

const email = 'fixture@audit.invalid'
const secret = 'SyntheticMarker_636_001'
const failures = []
const results = []

function check(name, fn, assertFn) {
  const t = structuredClone(base)
  const mutated = fn(t.spans.span_2, t)
  const raw = typeof mutated === 'string' ? mutated : JSON.stringify(t)
  const out = audit_moon_trace(raw)
  const r = out ? JSON.parse(out) : {}
  const echo = out.includes(email) || out.includes(secret)
  let ok = false
  let err = null
  try {
    assertFn(r, out, echo)
    ok = !echo
  } catch (e) {
    err = e.message
  }
  results.push({name, ok, structure: r.structure_verdict, privacy: r.privacy_verdict, publishable: r.publishable, echo, rules: r.findings?.map(x => x.rule_id) ?? [], err})
  if (!ok) failures.push({name, err, echo})
}

const must = (cond, msg) => { if (!cond) throw new Error(msg) }

check('clean', () => {}, r => must(r.structure_verdict === 'GO' && r.privacy_verdict === 'GO' && r.publishable === true, 'expected clean GO/GO/publishable=true'))
check('plain-email', s => { s.input = email }, r => must(r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'R06-PII-EMAIL'), 'plain-email'))
check('metadata-email', s => { s.metadata.owner = email }, r => must(r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'R06-PII-EMAIL'), 'metadata-email'))
check('metadata-key-value', s => { s.metadata.api_key = secret }, (r, out) => must(r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'R06-SECRET') && !out.includes('api_key'), 'metadata-key-value'))
check('input-json-key-value', s => { s.input = JSON.stringify({api_key: secret}) }, r => must(r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'R06-SECRET'), 'input-json-key-value'))
check('extension', s => { s.custom_text = email }, r => must(r.structure_verdict === 'HOLD' && r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-UNKNOWN-EXTENSION-FIELD'), 'extension'))
check('malformed-events', s => { s.events = [email] }, r => must(r.structure_verdict === 'HOLD' && r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-MALFORMED-EVENTS'), 'malformed-events'))
check('malformed-error', s => { s.error_message = {message: email} }, r => must(r.structure_verdict === 'HOLD' && r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-MALFORMED-ERROR-MESSAGE'), 'malformed-error'))
check('invalid-status', s => { s.status = 'Unknown' }, r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-INVALID-STATUS'), 'invalid-status'))
check('running', s => { s.status = 'Running'; s.end_time_ms = null }, r => must(r.publishable === false && r.incomplete_spans >= 1 && r.findings.some(f => f.rule_id === 'MT-SPAN-RUNNING'), 'running'))
check('no-start', s => { delete s.start_time_ms }, r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-MISSING-START'), 'no-start'))
check('no-end', s => { s.end_time_ms = null }, r => must(r.publishable === false && r.missing_end_spans === 1 && r.findings.some(f => f.rule_id === 'MT-MISSING-END'), 'no-end'))
check('orphan', s => { s.parent_id = 'bad' }, r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-MISSING-PARENT'), 'orphan'))
check('second-root', s => { s.parent_id = null }, r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-MULTIPLE-ROOTS'), 'second-root'))
check('empty', () => '  ', r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-EMPTY-DATASET'), 'empty'))
check('trace-reversed', (s, t) => { t.end_time_ms = t.start_time_ms - 10 }, r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'MT-CLOCK-SKEW'), 'trace-reversed'))
check('repeat-trace', (s, t) => `${JSON.stringify(t)}\n${JSON.stringify(t)}`, r => must(r.structure_verdict === 'HOLD' && r.publishable === false && r.scoped_mapping.dup_trace_ids === 1 && r.findings.some(f => f.rule_id === 'MT-DUP-TRACE-ID'), 'repeat-trace'))
check('metadata-context', s => { s.input = `api_key=${secret}` }, r => must(r.privacy_verdict === 'HOLD' && r.publishable === false && r.findings.some(f => f.rule_id === 'R06-SECRET'), 'metadata-context'))

// Real Trace + Sidecar pairing controls using the exact SAME sidecar
const sidecar = JSON.stringify({
  trace_id: 'pair_ok',
  turns: [
    {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'Fetch'},
    {turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:05Z', content: 'Done', citations: [{claim_id: 'c1', span_ids: ['span_2'], role: 'supporting'}]},
  ],
  span_bindings: [{span_id: 'span_2', expected_tool_name: 'tool.fetch', expected_end_time_ms: 1798538403000}],
})
const makePairTrace = (id, endMs = 1798538403000, includeSpan2 = true) => {
  const spans = {
    span_1: {id: 'span_1', parent_id: null, trace_id: id, name: 'agent.run', start_time_ms: 1798538400000, end_time_ms: endMs + 1000, duration_ms: 1000, input: 'q', output: 'a', status: 'Ok', error_message: null, metadata: {}, events: []},
  }
  if (includeSpan2) {
    spans.span_2 = {id: 'span_2', parent_id: 'span_1', trace_id: id, name: 'tool.fetch', start_time_ms: 1798538401000, end_time_ms: endMs, duration_ms: 1000, input: 'clean', output: 'ok', status: 'Ok', error_message: null, metadata: {}, events: []}
  }
  return JSON.stringify({id, root_span_id: 'span_1', start_time_ms: 1798538400000, end_time_ms: endMs + 1000, spans})
}

const pairingCases = [
  ['pair-valid', makePairTrace('pair_ok'), 'GO', null],
  ['pair-wrong-trace', makePairTrace('pair_wrong'), 'HOLD', 'PAIRED-TRACE-MISMATCH'],
  ['pair-altered-time', makePairTrace('pair_ok', 1798538407000), 'HOLD', 'R08-FUTURE-EVIDENCE'],
  ['pair-missing-span', makePairTrace('pair_ok', 1798538403000, false), 'HOLD', 'PAIRED-MISSING-SPAN'],
  ['pair-no-cross-trace-bleed', `${makePairTrace('pair_ok', 1798538403000, false)}\n${makePairTrace('pair_other')}`, 'HOLD', 'PAIRED-MISSING-SPAN'],
  ['pair-dup-trace', `${makePairTrace('pair_ok')}\n${makePairTrace('pair_ok')}`, 'HOLD', 'PAIRED-DUP-TRACE-ID'],
]

for (const [name, traceRaw, expectV, expectRule] of pairingCases) {
  const out = audit_moon_trace_paired(traceRaw, sidecar)
  const rep = JSON.parse(out)
  const ok = rep.verdict === expectV && (!expectRule || rep.findings.some(f => f.rule_id === expectRule)) && !out.includes('pair_ok')
  results.push({name, ok, verdict: rep.verdict, verified: rep.verified_citations, rules: rep.findings.map(f => f.rule_id)})
  if (!ok) failures.push({name, rep})
}

console.log(JSON.stringify({ok: failures.length === 0, total: results.length, failed: failures.length, results}, null, 2))
if (failures.length > 0) process.exit(1)

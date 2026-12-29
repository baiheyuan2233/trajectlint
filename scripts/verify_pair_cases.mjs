import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Automated assertions for all 18 `review-0e21410/pair.mjs` boundary cases
// plus order-invariance, allow_empty_output, and content fingerprint verification.

const {audit_moon_trace_paired: pair} = await import(
  pathToFileURL(resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js')),
)

const ts = n => new Date(Date.UTC(2026, 11, 30, 10, 0, n)).toISOString()
const ms = n => Date.parse(ts(n))
const span = (id, parent_id, name, start, end) => ({
  id, trace_id: 'T', parent_id, name,
  start_time_ms: ms(start), end_time_ms: ms(end), duration_ms: 1000 * (end - start),
  input: 'clean',
  output: 'A complete, unambiguous tool result used for testing the binding of a single answer.',
  status: 'Ok', metadata: {}, error_message: null, events: [],
})
const trace = {id: 'T', start_time_ms: ms(0), end_time_ms: ms(6), root_span_id: 'r', spans: {r: span('r', null, 'agent.run', 0, 6), s: span('s', 'r', 'tool.fetch', 1, 3)}}
const sc = {trace_id: 'T', turns: [{role: 'assistant', turn_index: 1, timestamp: ts(5), citations: [{claim_id: 'q', span_ids: ['s'], role: 'supporting'}]}], span_bindings: [{span_id: 's', expected_tool_name: 'tool.fetch', expected_end_time_ms: ms(3), delivered_at: ts(4)}]}

const failures = []
const results = []
const must = (cond, msg) => { if (!cond) throw new Error(msg) }

function check(name, expectedVerdict, fn, extraCheck) {
  const [t, c] = structuredClone([trace, sc])
  const a = c.turns[0], b = c.span_bindings[0]
  fn(t.spans.s, a, a.citations[0], b, c, t)
  const raw = pair(JSON.stringify(t), JSON.stringify(c))
  const r = raw ? JSON.parse(raw) : {verdict: 'REJECT'}
  let ok = false, err = null
  try {
    must(r.verdict === expectedVerdict, `expected ${expectedVerdict}, got ${r.verdict}`)
    if (r.verdict !== 'REJECT') {
      must(r.verified_citations + r.failed_citations + r.unverifiable_citations === r.total_citations, 'three-state sum mismatch')
    }
    if (expectedVerdict === 'GO') must(r.verified_citations >= 1, 'GO requires verified >= 1')
    if (extraCheck) extraCheck(r)
    ok = true
  } catch (e) {
    err = e.message
  }
  results.push({name, ok, verdict: r.verdict, verified: r.verified_citations, failed: r.failed_citations, unv: r.unverifiable_citations, total: r.total_citations, content_verified: r.content_verified, rules: r.findings?.map(f => f.rule_id) ?? [], err})
  if (!ok) failures.push({name, err})
}

check('valid', 'GO', () => {}, r => must(r.verified_citations === 1 && r.content_verified === false, 'valid'))
check('future', 'HOLD', (s, a, c, b) => { b.delivered_at = ts(6) }, r => must(r.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'), 'future'))
check('empty-ids', 'HOLD', (s, a, c) => { c.span_ids = [] })
check('null-citation', 'HOLD', (s, a) => { a.citations = [null] })
check('missing-ids', 'HOLD', (s, a, c) => { delete c.span_ids })
check('mixed-empty', 'HOLD', (s, a) => { a.citations.push({span_ids: []}) })
check('pre-finish', 'HOLD', (s, a, c, b) => { b.delivered_at = ts(2) }, r => must(r.findings.some(f => f.rule_id === 'R08-INVALID-ASYNC-LIFECYCLE'), 'pre-finish'))
check('number-delivery', 'HOLD', (s, a, c, b) => { b.delivered_at = ms(6) }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-INVALID-DELIVERY'), 'number-delivery'))
check('invalid-end-type', 'HOLD', (s, a, c, b) => { b.expected_end_time_ms = 'broken' }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-INVALID-EXPECTED-END'), 'invalid-end-type'))
check('two-deliveries', 'HOLD', (s, a, c, b, d) => { d.span_bindings.unshift({...b, delivered_at: ts(6)}) }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-DUP-SPAN-BINDING'), 'two-deliveries'))
check('two-reversed', 'HOLD', (s, a, c, b, d) => { d.span_bindings.push({...b, delivered_at: ts(6)}) }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-DUP-SPAN-BINDING'), 'two-reversed'))
check('failed-support', 'HOLD', s => { s.status = 'Error' }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-INCOMPLETE-OR-FAILED-SPAN'), 'failed-support'))
check('unknown-role-failed', 'HOLD', (s, a, c) => { s.status = 'Error'; c.role = 'unknown' }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-INVALID-ROLE'), 'unknown-role-failed'))
check('broken-parent', 'HOLD', s => { s.parent_id = 'absent' }, r => must(r.source_structure_verdict === 'HOLD' && r.verified_citations === 0, 'broken-parent'))
check('wrong-trace', 'HOLD', s => { s.trace_id = 'elsewhere' }, r => must(r.source_structure_verdict === 'HOLD' && r.verified_citations === 0, 'wrong-trace'))
check('changed-result', 'HOLD', s => { s.output = '' }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-EMPTY-OUTPUT'), 'changed-result'))
check('extra-binding', 'HOLD', (s, a, c, b, d) => { d.span_bindings.push({...b, span_id: 'missing'}) }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-ORPHAN-BINDING'), 'extra-binding'))
check('bad-turn', 'HOLD', (s, a, c, b, d) => { d.turns.push({role: 'Assistant', timestamp: ts(6), citations: []}) }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-INVALID-TURN-ROLE'), 'bad-turn'))
// Extra contract checks
check('allow-empty-output', 'GO', (s, a, c, b) => { s.output = ''; b.allow_empty_output = true })
check('bad-content-fingerprint', 'HOLD', (s, a, c, b) => { b.expected_output_fingerprint = '0000000000000000' }, r => must(r.findings.some(f => f.rule_id === 'PAIRED-CONTENT-MISMATCH') && r.content_verified === false, 'bad-fp'))

// Order-invariance assertion on two-deliveries vs two-reversed
const d1 = results.find(x => x.name === 'two-deliveries')
const d2 = results.find(x => x.name === 'two-reversed')
must(d1.verdict === d2.verdict && d1.verified === d2.verified && d1.failed === d2.failed, 'two-deliveries must be order-invariant')

console.log(JSON.stringify({ok: failures.length === 0, total: results.length, failed: failures.length, failures, results}, null, 2))
if (failures.length > 0) process.exit(1)

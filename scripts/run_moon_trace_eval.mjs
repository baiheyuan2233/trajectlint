import {readFileSync} from 'node:fs'
import {audit_moon_trace, audit_sidecar} from '../integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js'

// One-command Moon Trace offline evaluation runner using pure MoonBit JS bridge.
// Prints a 3-column summary table (Structure | Privacy | Answer Provenance) + verifiable JSON.

function assert(cond, msg) {
  if (!cond) {
    console.error('MOON_TRACE_EVAL FAILED:', msg)
    process.exit(1)
  }
}

const batchPath = 'integration/moon_trace/fixtures/batch.jsonl'
const batchRaw = readFileSync(batchPath, 'utf8')
const baseOut = audit_moon_trace(batchRaw)
assert(baseOut !== '', 'baseline audit_moon_trace returned empty string')
const base = JSON.parse(baseOut)

// Exact locked baseline assertions for Group A (real moon-trace@0.1.3 export on synthetic input)
assert(base.traces === 32, `expected 32 traces, got ${base.traces}`)
assert(base.spans === 64, `expected 64 spans, got ${base.spans}`)
assert(base.unique_trace_ids === 32, `expected 32 trace_ids, got ${base.unique_trace_ids}`)
assert(base.unique_local_span_ids === 2, `expected 2 local span_ids, got ${base.unique_local_span_ids}`)
assert(base.false_cross_trace_dups === 0, `expected 0 false dups, got ${base.false_cross_trace_dups}`)
assert(base.privacy.ip_leaks === 32, `expected 32 input IPs, got ${base.privacy.ip_leaks}`)
assert(base.privacy.by_field_ip.input === 32, `expected by_field_ip.input=32`)
assert(base.privacy.example_emails_observed === 32, `expected 32 example emails, got ${base.privacy.example_emails_observed}`)
assert(base.privacy.email_leaks === 0, `expected 0 non-example emails, got ${base.privacy.email_leaks}`)
assert(base.root_end_delta_ms['1'] === 28 && base.root_end_delta_ms['0'] === 4, `unexpected root_end_delta_ms: ${JSON.stringify(base.root_end_delta_ms)}`)
assert(base.structure_verdict === 'GO', `expected structure GO`)
assert(base.privacy_verdict === 'HOLD', `expected privacy HOLD`)
assert(base.publishable === false, `expected publishable=false`)
assert(base.answer_provenance.status === 'unavailable' && base.answer_provenance.not_applicable === true, `expected unavailable/not_applicable`)
assert(!baseOut.includes('192.0.2.45') && !baseOut.includes('review@example.org') && !baseOut.includes('trace_ed214730'), 'baseline report must not echo raw IDs or values')

// Deterministic Group B variants built from trace #1 (never modifies fixtures/batch.jsonl)
const template = JSON.parse(batchRaw.split(/\r?\n/)[0])
const clone = () => structuredClone(template)

function runVariant(name, mutate, check) {
  const row = clone()
  const raw = typeof mutate === 'function' ? (mutate(row) ?? JSON.stringify(row)) : mutate
  const out = audit_moon_trace(raw)
  assert(out !== '', `variant ${name} returned empty string`)
  const rep = JSON.parse(out)
  check(rep, out)
  return {
    name,
    structure: rep.structure_verdict,
    privacy: rep.privacy_verdict,
    provenance: rep.answer_provenance.status,
    rules: [...new Set(rep.findings.map(f => f.rule_id))],
  }
}

const variants = [
  runVariant('missing-parent', r => { r.spans.span_2.parent_id = 'ghost_span' }, rep => {
    assert(rep.structure_verdict === 'HOLD' && rep.findings.some(f => f.rule_id === 'MT-MISSING-PARENT'), 'missing-parent')
  }),
  runVariant('parent-cycle', r => { r.spans.span_1.parent_id = 'span_2'; r.spans.span_2.parent_id = 'span_1' }, rep => {
    assert(rep.structure_verdict === 'HOLD' && rep.findings.some(f => f.rule_id === 'MT-PARENT-CYCLE'), 'parent-cycle')
  }),
  runVariant('clock-skew', r => { r.spans.span_2.start_time_ms = 2000; r.spans.span_2.end_time_ms = 1999 }, rep => {
    assert(rep.structure_verdict === 'HOLD' && rep.findings.some(f => f.rule_id === 'MT-CLOCK-SKEW'), 'clock-skew')
  }),
  runVariant('running-status', r => { r.spans.span_2.status = 'Running'; r.spans.span_2.end_time_ms = null }, rep => {
    assert(rep.running_spans === 1 && rep.missing_end_spans === 1 && rep.findings.some(f => f.rule_id === 'MT-SPAN-RUNNING'), 'running-status')
  }),
  runVariant('skipped-status', r => { r.spans.span_2.status = 'Skipped' }, rep => {
    assert(rep.skipped_spans === 1 && rep.findings.some(f => f.rule_id === 'MT-SPAN-SKIPPED'), 'skipped-status')
  }),
  runVariant('metadata-org-email', r => { r.spans.span_2.metadata.owner = 'synth@ietf.org'; r.spans.span_2.input = 'clean' }, (rep, out) => {
    assert(rep.privacy_verdict === 'HOLD' && rep.privacy.email_leaks === 1 && !out.includes('synth@ietf.org'), 'metadata-org-email')
  }),
  runVariant('event-secret-path', r => {
    r.spans.span_2.input = 'clean'
    r.spans.span_2.events.push({timestamp_ms: 1798568041618, name: 'dump', data: 'C:\\Users\\demo\\k.txt'})
  }, (rep, out) => {
    assert(rep.privacy_verdict === 'HOLD' && rep.privacy.path_leaks === 1 && !out.includes('demo\\k.txt'), 'event-secret-path')
  }),
  runVariant('uncertain-pem', r => { r.spans.span_2.output = '-----BEGIN PRIVATE KEY----- truncated' }, rep => {
    assert(rep.privacy_verdict === 'HOLD' && rep.publishable === false && rep.privacy.uncertain_redactions === 1, 'uncertain-pem')
  }),
]

// Explicit sidecar provenance controls (never auto-synthesized from raw Moon Trace)
const sidecarCases = [
  ['sidecar-valid', readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'), 'GO', null],
  ['sidecar-future', readFileSync('examples/future_evidence.jsonl', 'utf8'), 'HOLD', 'R08-FUTURE-EVIDENCE'],
  ['sidecar-missing', JSON.stringify({
    id: 'sc_missing', overall_status: 'success', turns: [
      {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'Hi.'},
      {turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:05Z', content: 'No citations.', tool_calls: []},
    ],
  }), 'HOLD', 'R08-UNVERIFIABLE-EVIDENCE'],
  ['sidecar-duplicate', JSON.stringify({
    id: 'sc_dup', overall_status: 'success', referenced_call_ids: ['c1'], turns: [
      {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'Go.'},
      {turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:06Z', content: 'Done.', citations: [{claim_id: 'k1', call_ids: ['c1'], role: 'supporting'}], tool_calls: [
        {call_id: 'c1', tool_name: 'http_fetch', url: 'https://docs.invalid/1', status: 'success', started_at: '2026-12-29T10:00:01Z', finished_at: '2026-12-29T10:00:02Z', http_status: 200, content: 'Synthetic sidecar payload alpha with sufficient UTF-8 bytes cleanly.'},
        {call_id: 'c1', tool_name: 'http_fetch', url: 'https://docs.invalid/2', status: 'success', started_at: '2026-12-29T10:00:03Z', finished_at: '2026-12-29T10:00:04Z', http_status: 200, content: 'Synthetic sidecar payload beta with completely different bytes cleanly.'},
      ]},
    ],
  }), 'HOLD', 'R02-DUP-CALL-ID'],
]

const sidecarResults = sidecarCases.map(([name, input, expectVerdict, expectRule]) => {
  const out = audit_sidecar(input)
  assert(out !== '', `sidecar ${name} returned empty string`)
  const rep = JSON.parse(out)
  assert(rep.verdict === expectVerdict, `sidecar ${name}: expected ${expectVerdict}, got ${rep.verdict}`)
  if (expectRule) {
    assert(rep.findings.some(f => f.rule_id === expectRule), `sidecar ${name}: expected rule ${expectRule}`)
  }
  return {name, verdict: rep.verdict, rule: expectRule, verified: rep.provenance.verified_citations, unverifiable: rep.provenance.unverifiable_citations, failed: rep.provenance.failed_citations}
})

console.log('=== Moon Trace Offline Evaluation Summary ===')
console.log('Scenario | Structure | Privacy | Answer Provenance')
console.log(`batch.jsonl (Group A, 32 traces) | ${base.structure_verdict} | ${base.privacy_verdict} | ${base.answer_provenance.status} (not_applicable=true)`)
for (const v of variants) {
  console.log(`${v.name} (Group B) | ${v.structure} | ${v.privacy} | ${v.provenance}`)
}
for (const s of sidecarResults) {
  console.log(`${s.name} (Sidecar) | - | - | ${s.verdict}${s.rule ? ` (${s.rule})` : ''}`)
}
console.log(JSON.stringify({
  ok: true,
  group_a_baseline: {
    traces: base.traces,
    spans: base.spans,
    unique_trace_ids: base.unique_trace_ids,
    unique_local_span_ids: base.unique_local_span_ids,
    false_cross_trace_dups: base.false_cross_trace_dups,
    ip_leaks: base.privacy.ip_leaks,
    email_leaks: base.privacy.email_leaks,
    example_emails_observed: base.privacy.example_emails_observed,
    root_end_delta_ms: base.root_end_delta_ms,
    structure_verdict: base.structure_verdict,
    privacy_verdict: base.privacy_verdict,
    publishable: base.publishable,
    answer_provenance: base.answer_provenance,
  },
  group_b_variants_passed: variants.length,
  sidecar_controls_passed: sidecarResults.length,
}))

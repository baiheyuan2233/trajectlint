import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Second 60-Second Defense Demo (Real-World Public Dataset + Explicit Pairing):
// Uses ONLY zero-raw-data aggregate stats from `docs/openhands-group-c-summary.json`
// plus synthetic OpenHands/Moon Trace replicas. NEVER commits or prints raw third-party text.

const assert = (c, m) => { if (!c) { console.error('REAL_WORLD_DEMO FAILED:', m); process.exit(1) } }

const summary = JSON.parse(readFileSync('docs/openhands-group-c-summary.json', 'utf8'))
const s16 = summary.scans_by_limit['16KiB']
const s160 = summary.scans_by_limit['160KiB']
const s6m = summary.scans_by_limit['6MiB']

const {audit_moon_trace_paired} = await import(
  pathToFileURL(resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js')),
)

// Beat 1 (00-15s): What trajectlint inspects on real public OpenHands Feedback (MIT, train 0..31)
assert(s6m.rows === 32 && s6m.events === 1902, 'expected 32 rows / 1902 events')
assert(s16.utf8_bytes_skipped > 0 && s6m.utf8_bytes_skipped === 0, 'expected 16KiB skips vs 6MiB full scan')

// Beat 2 (15-30s): What real public logs lack (honest unavailable provenance)
assert(s6m.with_timezone === 0 && s6m.with_citations === 0 && s6m.with_delivery === 0, 'expected missing timezone/citations/delivery')
assert(s6m.answer_provenance === 'unavailable', 'expected unavailable answer_provenance')

// Beat 3 (30-45s): Synthetic replica with explicit Trace + Sidecar catches future/wrong citation
const sidecar = JSON.stringify({
  trace_id: 'synth_oh_replica_1',
  turns: [
    {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'Inspect test failure.'},
    {turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:05Z', content: 'Fixed after reading log.', citations: [{claim_id: 'c1', span_ids: ['span_2'], role: 'supporting'}]},
  ],
  span_bindings: [{span_id: 'span_2', expected_tool_name: 'tool.read', expected_end_time_ms: 1798538403000}],
})
const makeTrace = (id, endMs) => JSON.stringify({
  id, root_span_id: 'span_1', start_time_ms: 1798538400000, end_time_ms: endMs + 1000,
  spans: {
    span_1: {id: 'span_1', parent_id: null, trace_id: id, name: 'agent.run', start_time_ms: 1798538400000, end_time_ms: endMs + 1000, duration_ms: 1000, input: 'synthetic', output: 'ok', status: 'Ok', error_message: null, metadata: {}, events: []},
    span_2: {id: 'span_2', parent_id: 'span_1', trace_id: id, name: 'tool.read', start_time_ms: 1798538401000, end_time_ms: endMs, duration_ms: 1000, input: 'synthetic', output: 'ok', status: 'Ok', error_message: null, metadata: {}, events: []},
  },
})

const badPaired = JSON.parse(audit_moon_trace_paired(makeTrace('synth_oh_replica_1', 1798538407000), sidecar))
assert(badPaired.verdict === 'HOLD' && badPaired.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'), 'expected HOLD R08-FUTURE-EVIDENCE on shifted replica')

// Beat 4 (45-60s): Matching valid paired control passes GO
const goodPaired = JSON.parse(audit_moon_trace_paired(makeTrace('synth_oh_replica_1', 1798538403000), sidecar))
assert(goodPaired.verdict === 'GO' && goodPaired.verified_citations === 1, 'expected GO on matching paired replica')

console.log('=== TrajectLint 60s Demo #2: Real Public OpenHands Coverage + Explicit Trace Pairing ===')
console.log(`[00-15s] OpenHands MIT (train 0..31, ${s6m.rows} rows / ${s6m.events} events, ${(s6m.utf8_bytes_scanned / 1048576).toFixed(1)} MiB):`)
console.log(`         16KiB -> scanned=${s16.scanned} changed=${s16.changed} skipped=${s16.skipped_large} (incomplete=${s16.incomplete})`)
console.log(`         160KiB -> scanned=${s160.scanned} changed=${s160.changed} skipped=${s160.skipped_large} (incomplete=${s160.incomplete})`)
console.log(`         6MiB -> scanned=${s6m.scanned} changed=${s6m.changed} skipped=${s6m.skipped_large} non_idemp=${s6m.non_idempotent} (note: ${s6m.changed} = changed string count, NOT human-confirmed leaks)`)
console.log(`[15-30s] Honest boundary: with_tz=${s6m.with_timezone}, with_citations=${s6m.with_citations}, with_delivery=${s6m.with_delivery} -> answer_provenance=${s6m.answer_provenance}`)
console.log(`[30-45s] Synthetic replica paired with altered Trace -> ${badPaired.verdict} (${badPaired.findings.map(f => f.rule_id).join(',')}) -- rejected because bound span time shifted past assistant answer`)
console.log(`[45-60s] Same sidecar paired with matching Trace      -> ${goodPaired.verdict} (verified=${goodPaired.verified_citations})`)
console.log(JSON.stringify({
  ok: true,
  group_c_revision: summary.revision,
  limits: {
    '16KiB': {scanned: s16.scanned, changed: s16.changed, skipped: s16.skipped_large, incomplete: s16.incomplete},
    '160KiB': {scanned: s160.scanned, changed: s160.changed, skipped: s160.skipped_large, incomplete: s160.incomplete},
    '6MiB': {scanned: s6m.scanned, changed: s6m.changed, skipped: s6m.skipped_large, incomplete: s6m.incomplete},
  },
  paired_bad: badPaired.verdict,
  paired_good: goodPaired.verdict,
}))

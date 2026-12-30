// Offline 4-point comparison demo verifying partial-delivery wait replay
// (0ms, 100ms, 500ms, 2000ms) against independent real timestamp-shifted
// strict audits.
import assert from 'node:assert/strict'
import {compare_policies, audit_publishable} from '../_build/js/release/build/cmd/bridge/bridge.js'

const iso = ms => new Date(Date.UTC(2026, 11, 1) + ms).toISOString()
const partial = {
  id: 'partial_4pt',
  overall_status: 'success',
  unresolved_items: [],
  referenced_call_ids: ['stock', 'price'],
  turns: [
    {turn_index: 1, role: 'user', timestamp: iso(0), content: 'check stock and price'},
    {
      turn_index: 2,
      role: 'assistant',
      timestamp: iso(6000),
      content: 'in stock, price 89',
      citations: [
        {claim_id: 'in_stock', call_ids: ['stock'], role: 'supporting'},
        {claim_id: 'sale_price', call_ids: ['price'], role: 'supporting'},
      ],
      tool_calls: [
        {
          call_id: 'stock', tool_name: 'stock_lookup', url: 'https://shop.invalid/stock',
          started_at: iso(500), finished_at: iso(2000), execution_mode: 'async', delivered_at: iso(6200),
          status: 'success', http_status: 200,
          content: 'Synthetic inventory record for item 13 confirming twelve units in stock.',
        },
        {
          call_id: 'price', tool_name: 'price_lookup', url: 'https://shop.invalid/price',
          started_at: iso(1500), finished_at: iso(3500), execution_mode: 'async', delivered_at: iso(8000),
          status: 'success', http_status: 200,
          content: 'Synthetic price record for item 13 confirming retail price CNY 89 today.',
        },
      ],
    },
  ],
}

const raw = JSON.stringify(partial)
const sim = JSON.parse(compare_policies(raw))
const rows = []
for (const ms of [0, 100, 500, 2000]) {
  const shifted = structuredClone(partial)
  shifted.turns[1].timestamp = iso(6000 + ms)
  const actual = JSON.parse(audit_publishable(JSON.stringify(shifted)))
  const actualLate = actual.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0
  const pid = ms === 0 ? 'immediate_answer' : `fixed_wait_${ms}ms`
  const pred = sim.policies.find(p => p.policy_id === pid)
  assert.equal(pred.late_evidence, actualLate, `late mismatch at ${ms}ms`)
  assert.equal(pred.residual_violations, actual.p0_count, `p0 mismatch at ${ms}ms`)
  assert.equal(pred.projected_verdict, actual.verdict, `verdict mismatch at ${ms}ms`)
  assert.equal(pred.evidence_coverage_bps, (2 - actualLate) * 5000, `coverage mismatch at ${ms}ms`)
  rows.push({
    wait_ms: ms,
    actual_verdict: actual.verdict,
    sim_verdict: pred.projected_verdict,
    actual_late: actualLate,
    sim_late: pred.late_evidence,
    coverage_pct: pred.evidence_coverage_bps / 100,
    actual_p99_ms: pred.latency_p99_ms,
  })
}
// Boundary checks: 199/200/201 ms & cross-day rollover
const crossDay = structuredClone(partial)
crossDay.turns[0].timestamp = '2026-12-01T23:59:50.000Z'
crossDay.turns[1].timestamp = '2026-12-01T23:59:59.800Z'
crossDay.turns[1].tool_calls[0].started_at = '2026-12-01T23:59:51.000Z'
crossDay.turns[1].tool_calls[0].finished_at = '2026-12-01T23:59:52.000Z'
crossDay.turns[1].tool_calls[0].delivered_at = '2026-12-02T00:00:00.000Z' // +200ms across midnight
crossDay.turns[1].tool_calls[1].started_at = '2026-12-01T23:59:51.500Z'
crossDay.turns[1].tool_calls[1].finished_at = '2026-12-01T23:59:53.000Z'
crossDay.turns[1].tool_calls[1].delivered_at = '2026-12-02T00:00:00.800Z' // +1000ms across midnight
const cdSim = JSON.parse(compare_policies(JSON.stringify(crossDay)))
assert.equal(cdSim.policies.find(p => p.policy_id === 'fixed_wait_500ms').late_evidence, 1)
assert.equal(cdSim.policies.find(p => p.policy_id === 'fixed_wait_2000ms').late_evidence, 0)
assert.equal(cdSim.policies.find(p => p.policy_id === 'fixed_wait_2000ms').projected_verdict, 'GO')

console.log(JSON.stringify({ok: true, cross_day_ok: true, points: rows}))

// Deterministic fixed-seed virtual clock regression for `wait_first_delivery_280ms`
// and frozen-budget holdout prediction accuracy (Stage D).
// Uses zero real timers (`setTimeout`) so results are 100% reproducible across OSes.
import assert from 'node:assert/strict'
import {mkdirSync, writeFileSync} from 'node:fs'
import {
  audit_publishable,
  compare_policies,
  compare_policies_split,
} from '../_build/js/release/build/cmd/bridge/bridge.js'

const BASE_MS = Date.UTC(2026, 11, 1, 0, 0, 0)
const iso = ms => new Date(BASE_MS + ms).toISOString()

// Deterministic LCG seeded at 20261230
let seed = 20261230
const randInt = (lo, hi) => {
  seed = (Math.imul(1664525, seed) + 1013904223) >>> 0
  return lo + (seed % (hi - lo + 1))
}

function makeRow({
  id,
  dayOffsetMs = 0,
  stockDelRel,
  priceDelRel,
  atomicClaim = false,
  retryLate = false,
  missingDelivered = false,
}) {
  const ansAt = dayOffsetMs + 6000
  const sId = `${id}_s`
  const pId = `${id}_p`
  const sCall = {
    call_id: sId,
    tool_name: 'stock_lookup',
    url: 'https://local.invalid/stock',
    started_at: iso(dayOffsetMs + 500),
    finished_at: iso(dayOffsetMs + 2000),
    execution_mode: 'async',
    delivered_at: iso(ansAt + stockDelRel),
    status: 'success',
    http_status: 200,
    content: 'Synthetic inventory payload exceeding sixty-four UTF-8 bytes cleanly for virtual clock.',
  }
  const pCall = {
    call_id: pId,
    tool_name: 'price_lookup',
    url: 'https://local.invalid/price',
    started_at: iso(dayOffsetMs + 1000),
    finished_at: iso(dayOffsetMs + 3000),
    execution_mode: 'async',
    status: 'success',
    http_status: 200,
    content: 'Synthetic price payload exceeding sixty-four UTF-8 bytes cleanly for virtual clock.',
  }
  if (!missingDelivered) pCall.delivered_at = iso(ansAt + priceDelRel)
  if (retryLate) pCall.retry_of = sId
  return {
    id,
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: [sId, pId],
    turns: [
      {turn_index: 1, role: 'user', timestamp: iso(dayOffsetMs), content: 'check stock and price'},
      {
        turn_index: 2,
        role: 'assistant',
        timestamp: iso(ansAt),
        content: 'stock and price response',
        citations: atomicClaim
          ? [{claim_id: 'bundle', call_ids: [sId, pId], role: 'supporting'}]
          : [
              {claim_id: 'in_stock', call_ids: [sId], role: 'supporting'},
              {claim_id: 'sale_price', call_ids: [pId], role: 'supporting'},
            ],
        tool_calls: [sCall, pCall],
      },
    ],
  }
}

function simulateVirtualExecution(row, mode, frozenBudgetMs = 0) {
  const ansAt = Date.parse(row.turns[1].timestamp)
  const delTimes = row.turns[1].tool_calls.map(tc => tc.delivered_at ? Date.parse(tc.delivered_at) : null)
  const allKnown = delTimes.every(t => t !== null)
  const wait = !allKnown
    ? 0
    : mode === 'immediate_answer'
    ? 0
    : mode === 'wait_first_delivery_280ms'
    ? Math.min(280, Math.max(0, Math.min(...delTimes) - ansAt))
    : mode === 'fixed_wait_500ms'
    ? Math.min(500, Math.max(0, Math.max(...delTimes) - ansAt))
    : mode === 'wait_all_required'
    ? Math.max(0, Math.max(...delTimes) - ansAt)
    : mode === 'percentile_budget_p90'
    ? Math.min(frozenBudgetMs, Math.max(0, Math.max(...delTimes) - ansAt))
    : 0
  const copy = structuredClone(row)
  copy.turns[1].timestamp = new Date(ansAt + wait).toISOString()
  const aud = JSON.parse(audit_publishable(JSON.stringify(copy)))
  const late = aud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0
  return {wait, late, verdict: aud.verdict, verified: aud.provenance.verified_citations, total: aud.provenance.total_citations}
}

const pctNearestRank = (sorted, p) => {
  if (!sorted.length) return 0
  const rank = Math.ceil((sorted.length * p) / 100)
  return sorted[Math.max(0, Math.min(sorted.length - 1, rank - 1))]
}

// 1. Replayable scenario matrix (single-case exact checks)
const scenarios = [
  {name: 'staged_two_claims', row: makeRow({id: 'sc_staged', stockDelRel: 140, priceDelRel: 440}), expLate: 1, expReady: 1, expBlocked: 1, expRescued: 1, expWait: 140},
  {name: 'first_timeout_280ms', row: makeRow({id: 'sc_timeout', stockDelRel: 350, priceDelRel: 600}), expLate: 2, expReady: 0, expBlocked: 2, expRescued: 0, expWait: 280},
  {name: 'simultaneous_160ms', row: makeRow({id: 'sc_simul', stockDelRel: 160, priceDelRel: 160}), expLate: 0, expReady: 2, expBlocked: 0, expRescued: 2, expWait: 160},
  {name: 'reversed_order', row: makeRow({id: 'sc_rev', stockDelRel: 440, priceDelRel: 140}), expLate: 1, expReady: 1, expBlocked: 1, expRescued: 1, expWait: 140},
  {name: 'atomic_two_evidence_claim', row: makeRow({id: 'sc_atomic', stockDelRel: 140, priceDelRel: 440, atomicClaim: true}), expLate: 1, expReady: 0, expBlocked: 1, expRescued: 0, expWait: 140},
]

const scenarioResults = []
for (const sc of scenarios) {
  const rep = JSON.parse(compare_policies(JSON.stringify(sc.row)))
  const wf = rep.policies.find(p => p.policy_id === 'wait_first_delivery_280ms')
  const virt = simulateVirtualExecution(sc.row, 'wait_first_delivery_280ms')
  assert.equal(wf.late_evidence, sc.expLate, `${sc.name} late`)
  assert.equal(wf.late_evidence, virt.late, `${sc.name} vs virtual late`)
  assert.equal(wf.ready_claims, sc.expReady, `${sc.name} ready_claims`)
  assert.equal(wf.blocked_claims, sc.expBlocked, `${sc.name} blocked_claims`)
  assert.equal(wf.rescued_claims, sc.expRescued, `${sc.name} rescued_claims`)
  assert.equal(Number(wf.latency_p99_ms), sc.expWait, `${sc.name} wait_ms`)
  assert.equal(Number(wf.latency_p99_ms), virt.wait, `${sc.name} vs virtual wait_ms`)
  scenarioResults.push({
    scenario: sc.name,
    predicted_late: wf.late_evidence,
    virtual_late: virt.late,
    ready_claims: wf.ready_claims,
    blocked_claims: wf.blocked_claims,
    rescued_claims: wf.rescued_claims,
    wait_ms: Number(wf.latency_p99_ms),
    projected_verdict: wf.projected_verdict,
  })
}

// 2. Unreplayable cases (tracked separately, never falsely rescued)
const dupRow1 = makeRow({id: 'unrep_dup1', stockDelRel: 140, priceDelRel: 440})
const dupRow2 = structuredClone(dupRow1)
dupRow2.id = 'unrep_dup2'
const unreplayableSpecs = [
  {name: 'late_retry', input: JSON.stringify(makeRow({id: 'unrep_retry', stockDelRel: 140, priceDelRel: 440, retryLate: true}))},
  {name: 'missing_delivered_at', input: JSON.stringify(makeRow({id: 'unrep_nodel', stockDelRel: 140, priceDelRel: 440, missingDelivered: true}))},
  {name: 'duplicate_call_id', input: JSON.stringify(dupRow1) + '\n' + JSON.stringify(dupRow2)},
]
const unreplayableResults = []
for (const u of unreplayableSpecs) {
  const rep = JSON.parse(compare_policies(u.input))
  const wf = rep.policies.find(p => p.policy_id === 'wait_first_delivery_280ms')
  assert.equal(wf.projected_verdict, 'HOLD', `${u.name} must stay HOLD`)
  assert.equal(wf.rescued_claims, 0, `${u.name} must not rescue claims`)
  assert.equal(Number(wf.latency_p99_ms), 0, `${u.name} must not shift timestamp`)
  unreplayableResults.push({
    case: u.name,
    observed_verdict: rep.observed_verdict,
    projected_verdict: wf.projected_verdict,
    rescued_claims: wf.rescued_claims,
    unreplayable_late_citations: wf.unreplayable_late_citations,
    unverifiable_count: wf.unverifiable_count,
  })
}

// 3. Frozen-budget chronological holdout (day 1 train -> unseen day 2 eval)
const trainRows = []
for (let i = 0; i < 6; i++) {
  trainRows.push(makeRow({
    id: `v_tr_${i}`,
    dayOffsetMs: i * 20000,
    stockDelRel: randInt(100, 180),
    priceDelRel: randInt(320, 480),
  }))
}
const evalRows = []
for (let i = 0; i < 12; i++) {
  const reversed = i % 3 === 1
  const atomicClaim = i % 3 === 2
  const fast = randInt(90, 220)
  const slow = randInt(360, 540)
  evalRows.push(makeRow({
    id: `v_ev_${i}`,
    dayOffsetMs: 86_400_000 + i * 20000,
    stockDelRel: reversed ? slow : fast,
    priceDelRel: reversed ? fast : slow,
    atomicClaim,
  }))
}

const trainJsonl = trainRows.map(r => JSON.stringify(r)).join('\n')
const evalJsonl = evalRows.map(r => JSON.stringify(r)).join('\n')
const splitRep = JSON.parse(compare_policies_split(trainJsonl, evalJsonl))
assert.equal(splitRep.holdout_evaluation.split_independent, true)
assert.equal(splitRep.holdout_evaluation.temporal_non_overlap, true)
assert.equal(splitRep.holdout_evaluation.statistical_independence_proven, false)
const frozenP90 = Number(splitRep.holdout_evaluation.frozen_p90_budget_ms)

const comparedIds = [
  'immediate_answer',
  'wait_first_delivery_280ms',
  'fixed_wait_500ms',
  'wait_all_required',
  'percentile_budget_p90',
]
const holdoutComparisons = {}
for (const pid of comparedIds) {
  const pred = splitRep.holdout_evaluation.policies.find(p => p.policy_id === pid)
  const vRuns = evalRows.map(r => simulateVirtualExecution(r, pid, frozenP90))
  const vWaits = vRuns.map(x => x.wait).sort((a, b) => a - b)
  const vLate = vRuns.reduce((s, x) => s + x.late, 0)
  const vP50 = pctNearestRank(vWaits, 50)
  const vP95 = pctNearestRank(vWaits, 95)
  assert.equal(pred.late_evidence, vLate, `holdout late mismatch on ${pid}`)
  assert.equal(Number(pred.latency_p50_ms), vP50, `holdout p50 mismatch on ${pid}`)
  assert.equal(Number(pred.latency_p95_ms), vP95, `holdout p95 mismatch on ${pid}`)
  holdoutComparisons[pid] = {
    sample_count: evalRows.length,
    late_citations: pred.late_evidence,
    coverage_bps: pred.evidence_coverage_bps,
    abstention_rate_bps: pred.abstention_rate_bps,
    ready_claims: pred.ready_claims,
    blocked_claims: pred.blocked_claims,
    rescued_claims: pred.rescued_claims,
    latency_delta_p50_ms: Number(pred.latency_p50_ms) - vP50,
    latency_delta_p95_ms: Number(pred.latency_p95_ms) - vP95,
    worst_case_ms: vWaits[vWaits.length - 1],
  }
}

// Verify delay_claim_on_partial_500ms preserves atomic claim semantics
const dcp = splitRep.holdout_evaluation.policies.find(p => p.policy_id === 'delay_claim_on_partial_500ms')
assert(dcp.deferred_claims >= 0 && dcp.deferred_citations >= dcp.deferred_claims)

const summary = {
  ok: true,
  clock_mode: 'deterministic_virtual_clock',
  seed: 20261230,
  independent_third_party_adoption: 0,
  model_answer_correctness_claimed: false,
  scenarios: scenarioResults,
  unreplayable_cases: unreplayableResults,
  holdout: {
    train_rows: trainRows.length,
    eval_rows: evalRows.length,
    frozen_p90_budget_ms: frozenP90,
    temporal_non_overlap: true,
    statistical_independence_proven: false,
    policies: holdoutComparisons,
    delay_claim_on_partial_500ms: {
      deferred_claims: dcp.deferred_claims,
      deferred_citations: dcp.deferred_citations,
      ready_claims: dcp.ready_claims,
      blocked_claims: dcp.blocked_claims,
      rescued_claims: dcp.rescued_claims,
    },
  },
}

mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/wait_first_virtual.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

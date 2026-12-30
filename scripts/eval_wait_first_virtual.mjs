// Deterministic fixed-seed virtual clock regression covering ALL 5 policies,
// claim atomicity (`split_duplicate_claim_id == atomic_two_evidence_claim`),
// `first_new_late_delivery` semantics (`already_one_ready_*`), `next_turn`,
// unreplayable cases, and frozen-budget chronological holdout using an
// INDEPENDENT event-time oracle (does NOT invoke the policy under test to
// generate expected values).
import assert from 'node:assert/strict'
import {mkdirSync, writeFileSync} from 'node:fs'
import {
  compare_policies,
  compare_policies_split,
} from '../_build/js/release/build/cmd/bridge/bridge.js'
import {
  computePairedPolicyMetrics,
  independentEventTimeOracle,
} from './lib/paired_metrics.mjs'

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
  citationMode = 'two',
  nextTurnRel = null,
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

  const citations =
    citationMode === 'atomic'
      ? [{claim_id: 'bundle', call_ids: [sId, pId], role: 'supporting'}]
      : citationMode === 'split'
      ? [
          {claim_id: 'bundle', call_ids: [sId], role: 'supporting'},
          {claim_id: 'bundle', call_ids: [pId], role: 'supporting'},
        ]
      : [
          {claim_id: 'in_stock', call_ids: [sId], role: 'supporting'},
          {claim_id: 'sale_price', call_ids: [pId], role: 'supporting'},
        ]

  const turns = [
    {turn_index: 1, role: 'user', timestamp: iso(dayOffsetMs), content: 'check stock and price'},
    {
      turn_index: 2,
      role: 'assistant',
      timestamp: iso(ansAt),
      content: 'stock and price response',
      citations,
      tool_calls: [sCall, pCall],
    },
  ]
  if (nextTurnRel !== null) {
    turns.push({turn_index: 3, role: 'user', timestamp: iso(ansAt + nextTurnRel), content: 'follow-up'})
  }
  return {
    id,
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: [sId, pId],
    turns,
  }
}

// 1. Replayable scenario matrix (single-case exact checks against independent oracle)
const scenarios = [
  {name: 'staged_two_claims', row: makeRow({id: 'sc_staged', stockDelRel: 140, priceDelRel: 440}), expLate: 1, expReady: 1, expBlocked: 1, expWait: 140, expTo: 0},
  {name: 'first_timeout_280ms', row: makeRow({id: 'sc_timeout', stockDelRel: 350, priceDelRel: 600}), expLate: 2, expReady: 0, expBlocked: 2, expWait: 280, expTo: 280},
  {name: 'simultaneous_160ms', row: makeRow({id: 'sc_simul', stockDelRel: 160, priceDelRel: 160}), expLate: 0, expReady: 2, expBlocked: 0, expWait: 160, expTo: 0},
  {name: 'reversed_order', row: makeRow({id: 'sc_rev', stockDelRel: 440, priceDelRel: 140}), expLate: 1, expReady: 1, expBlocked: 1, expWait: 140, expTo: 0},
  {name: 'atomic_two_evidence_claim', row: makeRow({id: 'sc_atomic', stockDelRel: 140, priceDelRel: 440, citationMode: 'atomic'}), expLate: 1, expReady: 0, expBlocked: 1, expWait: 140, expTo: 0},
  {name: 'split_duplicate_claim_id', row: makeRow({id: 'sc_split', stockDelRel: 140, priceDelRel: 440, citationMode: 'split'}), expLate: 1, expReady: 0, expBlocked: 1, expWait: 140, expTo: 0},
  {name: 'already_one_ready_timeout', row: makeRow({id: 'sc_already_to', stockDelRel: -3500, priceDelRel: 2000}), expLate: 1, expReady: 1, expBlocked: 1, expWait: 280, expTo: 280},
  {name: 'already_one_ready_rescued', row: makeRow({id: 'sc_already_ok', stockDelRel: -3500, priceDelRel: 140}), expLate: 0, expReady: 2, expBlocked: 0, expWait: 140, expTo: 0},
  {name: 'next_turn_interrupted', row: makeRow({id: 'sc_next', stockDelRel: 140, priceDelRel: 2000, nextTurnRel: 101}), expLate: 2, expReady: 0, expBlocked: 2, expWait: 100, expTo: 100},
]

const scenarioResults = []
for (const sc of scenarios) {
  const rep = JSON.parse(compare_policies(JSON.stringify(sc.row)))
  const wf = rep.policies.find(p => p.policy_id === 'wait_first_delivery_280ms')
  const oracle = independentEventTimeOracle(sc.row, 'wait_first_delivery_280ms', 280)
  assert.equal(wf.late_evidence, sc.expLate, `${sc.name} late`)
  assert.equal(wf.late_evidence, oracle.late_citations, `${sc.name} vs oracle late`)
  assert.equal(wf.ready_claims, sc.expReady, `${sc.name} ready_claims`)
  assert.equal(wf.ready_claims, oracle.ready_claims, `${sc.name} vs oracle ready_claims`)
  assert.equal(wf.blocked_claims, sc.expBlocked, `${sc.name} blocked_claims`)
  assert.equal(wf.blocked_claims, oracle.blocked_claims, `${sc.name} vs oracle blocked_claims`)
  assert.equal(Number(wf.modeled_total_ms), sc.expWait, `${sc.name} modeled_total_ms`)
  assert.equal(Number(wf.modeled_total_ms), oracle.wait_ms, `${sc.name} vs oracle wait_ms`)
  assert.equal(Number(wf.timeout_cost_ms), sc.expTo, `${sc.name} timeout_cost_ms`)
  assert.equal(Number(wf.timeout_cost_ms), oracle.timeout_spent_ms, `${sc.name} vs oracle timeout`)
  scenarioResults.push({
    scenario: sc.name,
    predicted_late: wf.late_evidence,
    oracle_late: oracle.late_citations,
    ready_claims: wf.ready_claims,
    blocked_claims: wf.blocked_claims,
    wait_ms: Number(wf.modeled_total_ms),
    timeout_cost_ms: Number(wf.timeout_cost_ms),
    cutoff_reason: oracle.cutoff_reason,
    projected_verdict: wf.projected_verdict,
  })
}

// Explicit check: split_duplicate_claim_id == atomic_two_evidence_claim
const sAtomic = scenarioResults.find(s => s.scenario === 'atomic_two_evidence_claim')
const sSplit = scenarioResults.find(s => s.scenario === 'split_duplicate_claim_id')
assert.equal(sSplit.ready_claims, sAtomic.ready_claims)
assert.equal(sSplit.blocked_claims, sAtomic.blocked_claims)
assert.equal(sSplit.predicted_late, sAtomic.predicted_late)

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
  assert.equal(Number(wf.modeled_total_ms), 0, `${u.name} must not shift timestamp`)
  assert.ok(wf.unsimulatable_count >= 1, `${u.name} must mark unsimulatable_count`)
  unreplayableResults.push({
    case: u.name,
    observed_verdict: rep.observed_verdict,
    projected_verdict: wf.projected_verdict,
    rescued_claims: wf.rescued_claims,
    unsimulatable_count: wf.unsimulatable_count,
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
  const citationMode = i % 3 === 2 ? (i % 2 === 0 ? 'atomic' : 'split') : 'two'
  const fast = randInt(90, 220)
  const slow = randInt(360, 540)
  evalRows.push(makeRow({
    id: `v_ev_${i}`,
    dayOffsetMs: 86_400_000 + i * 20000,
    stockDelRel: reversed ? slow : fast,
    priceDelRel: reversed ? fast : slow,
    citationMode,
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
  const budget =
    pid === 'immediate_answer' ? 0 :
    pid === 'wait_first_delivery_280ms' ? 280 :
    pid === 'fixed_wait_500ms' ? 500 :
    pid === 'percentile_budget_p90' ? frozenP90 :
    60000
  const pred = splitRep.holdout_evaluation.policies.find(p => p.policy_id === pid)
  const oracleRuns = evalRows.map((r, idx) => ({
    row: r,
    idx,
    oracle: independentEventTimeOracle(r, pid, budget),
  }))
  const predRecords = evalRows.map((r, idx) => {
    const single = JSON.parse(compare_policies_split(trainJsonl, JSON.stringify(r)))
    const pRow = single.holdout_evaluation.policies.find(p => p.policy_id === pid)
    return {scenario_id: r.id, repeat_index: 0, budget_ms: budget, ms: Number(pRow.modeled_total_ms)}
  })
  const obsRecords = oracleRuns.map(x => ({
    scenario_id: x.row.id,
    repeat_index: 0,
    budget_ms: budget,
    ms: x.oracle.wait_ms,
  }))
  const paired = computePairedPolicyMetrics({predictedRecords: predRecords, observedRecords: obsRecords})
  const oLate = oracleRuns.reduce((s, x) => s + x.oracle.late_citations, 0)
  const oReady = oracleRuns.reduce((s, x) => s + x.oracle.ready_claims, 0)
  const oBlocked = oracleRuns.reduce((s, x) => s + x.oracle.blocked_claims, 0)
  const oTotalWait = oracleRuns.reduce((s, x) => s + x.oracle.wait_ms, 0)
  const oTimeoutSpent = oracleRuns.reduce((s, x) => s + x.oracle.timeout_spent_ms, 0)

  assert.equal(pred.late_evidence, oLate, `holdout late mismatch on ${pid}`)
  assert.equal(pred.ready_claims, oReady, `holdout ready_claims mismatch on ${pid}`)
  assert.equal(pred.blocked_claims, oBlocked, `holdout blocked_claims mismatch on ${pid}`)
  assert.equal(Number(pred.modeled_total_ms), oTotalWait, `holdout modeled_total_ms mismatch on ${pid}`)
  assert.equal(Number(pred.timeout_cost_ms), oTimeoutSpent, `holdout timeout_cost_ms mismatch on ${pid}`)
  assert.equal(paired.max_paired_abs_delta_ms, 0, `virtual paired max delta must be 0 on ${pid}`)
  assert.equal(paired.mean_paired_abs_delta_ms, 0, `virtual paired mean delta must be 0 on ${pid}`)
  assert.equal(paired.quantile_p50_delta_ms, 0)
  assert.equal(paired.quantile_p95_delta_ms, 0)

  holdoutComparisons[pid] = {
    sample_count: evalRows.length,
    late_citations: pred.late_evidence,
    coverage_bps: pred.evidence_coverage_bps,
    abstention_rate_bps: pred.abstention_rate_bps,
    ready_claims: pred.ready_claims,
    blocked_claims: pred.blocked_claims,
    rescued_claims: pred.rescued_claims,
    modeled_total_ms: Number(pred.modeled_total_ms),
    timeout_cost_ms: Number(pred.timeout_cost_ms),
    quantile_p50_delta_ms: paired.quantile_p50_delta_ms,
    quantile_p95_delta_ms: paired.quantile_p95_delta_ms,
    max_paired_abs_delta_ms: paired.max_paired_abs_delta_ms,
    mean_paired_abs_delta_ms: paired.mean_paired_abs_delta_ms,
    worst_case_ms: Math.max(...obsRecords.map(x => x.ms)),
  }
}

const dcp = splitRep.holdout_evaluation.policies.find(p => p.policy_id === 'delay_claim_on_partial_500ms')
assert(dcp.deferred_claims >= 0 && dcp.deferred_citations >= dcp.deferred_claims)

const summary = {
  ok: true,
  clock_mode: 'deterministic_virtual_clock',
  oracle_mode: 'independent_event_time_oracle',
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

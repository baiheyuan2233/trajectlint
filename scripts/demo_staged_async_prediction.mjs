// Real staged async dual-tool delivery experiment (Phase B + C):
// 1. Runs an earlier 4-trial `fit` batch to freeze a chronological P90 budget via
//    `compare_policies_split`.
// 2. Waits past the fit window (`train_max < eval_min`) and executes `no_wait` on
//    an 8-scenario matrix covering:
//      - first_early (repeat 0, 1)
//      - simultaneous (repeat 0)
//      - budget_timeout (repeat 0)
//      - reversed_order (repeat 0, 1)
//      - atomic_multi_evidence (repeat 0, 1)
// 3. FREEZES `frozen_p90_budget_ms` and ALL per-scenario offline predictions
//    BEFORE running ANY of the 4 wait policies.
// 4. Actually executes ALL 5 live policies with real async timers:
//    `immediate_answer`, `wait_first_delivery_280ms`, `fixed_wait_500ms`,
//    `percentile_budget_p90`, `wait_all_required`.
// 5. Keeps an explicit unexecuted group (`fixed_wait_2000ms`, all observed/delta
//    fields null) and unsimulatable group (`timeout_then_retry_500ms` +
//    unreplayable fixtures).
// 6. Computes paired prediction-vs-execution error metrics bound strictly by
//    `(scenario_id, repeat_index)` — never by sorted position — and cross-checks
//    offline predictions against an independent event-time oracle.
import assert from 'node:assert/strict'
import {mkdirSync, writeFileSync} from 'node:fs'
import {
  audit_publishable,
  compare_policies,
  compare_policies_split,
} from '../_build/js/release/build/cmd/bridge/bridge.js'
import {
  computePairedPolicyMetrics,
  independentEventTimeOracle,
} from './lib/paired_metrics.mjs'

const sleep = ms => new Promise(r => setTimeout(r, ms))

async function runStagedTrial(trialSpec, mode, frozenBudgetMs = 0) {
  const {scenario_id, repeat_index, aDelay, bDelay, atomicClaim} = trialSpec
  const uid = `${scenario_id}_${repeat_index}`
  const t0 = Date.now()
  const baseHr = process.hrtime.bigint()
  const elapsedMs = () => Number((process.hrtime.bigint() - baseHr) / 1000000n)
  const isoAt = relMs => new Date(t0 + Math.round(relMs)).toISOString()

  let aResolve, bResolve
  const aStarted = new Promise(r => { aResolve = r })
  const bStarted = new Promise(r => { bResolve = r })
  const bothStarted = Promise.all([aStarted, bStarted])

  const userMs = elapsedMs()
  const toolAPromise = (async () => {
    const startMs = elapsedMs()
    aResolve()
    await bothStarted
    await sleep(Math.max(20, Math.floor(aDelay * 0.4)))
    const finMs = elapsedMs()
    await sleep(Math.max(20, Math.floor(aDelay * 0.6)))
    const delMs = elapsedMs()
    return {
      call_id: `a_${uid}`, tool_name: 'stock_lookup', url: 'https://local.invalid/stock',
      status: 'success', started_at: isoAt(startMs), finished_at: isoAt(finMs),
      execution_mode: 'async', delivered_at: isoAt(delMs), http_status: 200,
      content: 'Synthetic Tool A inventory payload exceeding sixty-four UTF-8 bytes cleanly.',
    }
  })()

  const toolBPromise = (async () => {
    const startMs = elapsedMs()
    bResolve()
    await bothStarted
    await sleep(Math.max(20, Math.floor(bDelay * 0.4)))
    const finMs = elapsedMs()
    await sleep(Math.max(20, Math.floor(bDelay * 0.6)))
    const delMs = elapsedMs()
    return {
      call_id: `b_${uid}`, tool_name: 'price_lookup', url: 'https://local.invalid/price',
      status: 'success', started_at: isoAt(startMs), finished_at: isoAt(finMs),
      execution_mode: 'async', delivered_at: isoAt(delMs), http_status: 200,
      content: 'Synthetic Tool B price payload exceeding sixty-four UTF-8 bytes cleanly.',
    }
  })()

  await bothStarted
  let ansMs
  if (mode === 'immediate_answer') {
    ansMs = elapsedMs()
  } else if (mode === 'wait_first_delivery_280ms') {
    // True race against pending deliveries + 280ms cap (`first_new_late_delivery`)
    await Promise.race([toolAPromise, toolBPromise, sleep(280)])
    ansMs = elapsedMs()
  } else if (mode === 'fixed_wait_500ms') {
    await Promise.race([Promise.all([toolAPromise, toolBPromise]), sleep(500)])
    ansMs = elapsedMs()
  } else if (mode === 'percentile_budget_p90') {
    if (frozenBudgetMs > 0) {
      await Promise.race([Promise.all([toolAPromise, toolBPromise]), sleep(frozenBudgetMs)])
    }
    ansMs = elapsedMs()
  } else if (mode === 'wait_all_required') {
    await Promise.all([toolAPromise, toolBPromise])
    ansMs = elapsedMs()
  } else {
    throw new Error(`Unknown execution mode: ${mode}`)
  }

  const [a, b] = await Promise.all([toolAPromise, toolBPromise])
  const waitMs = Math.max(0, ansMs - userMs)
  const record = {
    id: `staged_${mode}_${uid}`,
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: [a.call_id, b.call_id],
    turns: [
      {turn_index: 1, role: 'user', timestamp: isoAt(userMs), content: 'check stock and price'},
      {
        turn_index: 2, role: 'assistant', timestamp: isoAt(ansMs), content: 'in stock and priced',
        citations: atomicClaim
          ? [{claim_id: 'bundle', call_ids: [a.call_id, b.call_id], role: 'supporting'}]
          : [
              {claim_id: 'in_stock', call_ids: [a.call_id], role: 'supporting'},
              {claim_id: 'sale_price', call_ids: [b.call_id], role: 'supporting'},
            ],
        tool_calls: [a, b],
      },
    ],
  }
  return {
    scenario_id,
    repeat_index,
    record,
    jsonl: JSON.stringify(record),
    waitMs,
  }
}

// 1. Fit batch (earlier time window, strictly disjoint from eval batch)
const fitSpecs = [0, 1, 2, 3].map(i => ({
  scenario_id: 'fit_baseline',
  repeat_index: i,
  aDelay: 120,
  bDelay: 420,
  atomicClaim: false,
}))
const fitTrials = []
for (const sp of fitSpecs) fitTrials.push(await runStagedTrial(sp, 'immediate_answer'))
const fitJsonl = fitTrials.map(t => t.jsonl).join('\n')
await sleep(50) // guarantee strict chronological gap: train_max < eval_min

// 2. Stable anonymous 8-trial evaluation matrix covering all 5 regimes
const evalSpecs = [
  {scenario_id: 'first_early', repeat_index: 0, aDelay: 120, bDelay: 440, atomicClaim: false},
  {scenario_id: 'first_early', repeat_index: 1, aDelay: 120, bDelay: 440, atomicClaim: false},
  {scenario_id: 'simultaneous', repeat_index: 0, aDelay: 160, bDelay: 160, atomicClaim: false},
  {scenario_id: 'budget_timeout', repeat_index: 0, aDelay: 340, bDelay: 620, atomicClaim: false},
  {scenario_id: 'reversed_order', repeat_index: 0, aDelay: 440, bDelay: 120, atomicClaim: false},
  {scenario_id: 'reversed_order', repeat_index: 1, aDelay: 440, bDelay: 120, atomicClaim: false},
  {scenario_id: 'atomic_multi_evidence', repeat_index: 0, aDelay: 120, bDelay: 440, atomicClaim: true},
  {scenario_id: 'atomic_multi_evidence', repeat_index: 1, aDelay: 120, bDelay: 440, atomicClaim: true},
]

// Step 2a: Execute `immediate_answer` FIRST to capture the baseline event stream
const baselineTrials = []
for (const sp of evalSpecs) baselineTrials.push(await runStagedTrial(sp, 'immediate_answer'))
const baselineJsonl = baselineTrials.map(t => t.jsonl).join('\n')

// Step 2b: FREEZE `frozen_p90_budget_ms` and ALL offline predictions BEFORE executing wait policies!
const splitOffline = JSON.parse(compare_policies_split(fitJsonl, baselineJsonl))
assert.equal(splitOffline.holdout_evaluation.split_independent, true)
assert.equal(splitOffline.holdout_evaluation.temporal_non_overlap, true)
assert.equal(splitOffline.holdout_evaluation.statistical_independence_proven, false)
const frozenP90BudgetMs = Number(splitOffline.holdout_evaluation.frozen_p90_budget_ms)
const pickCohort = id => splitOffline.holdout_evaluation.policies.find(p => p.policy_id === id)

const executedPolicies = [
  'immediate_answer',
  'wait_first_delivery_280ms',
  'fixed_wait_500ms',
  'percentile_budget_p90',
  'wait_all_required',
]

// Per-scenario frozen predictions keyed by `(scenario_id, repeat_index)`
const frozenPredByPolicy = {}
const budgetForPolicy = id => {
  if (id === 'immediate_answer') return 0
  if (id === 'wait_first_delivery_280ms') return 280
  if (id === 'fixed_wait_500ms') return 500
  if (id === 'percentile_budget_p90') return frozenP90BudgetMs
  if (id === 'wait_all_required') return 60000
  if (id === 'fixed_wait_2000ms') return 2000
  return 0
}

let oracleMatchedCount = 0
for (const pid of executedPolicies) {
  const b = budgetForPolicy(pid)
  frozenPredByPolicy[pid] = baselineTrials.map(tr => {
    const rowSplit = JSON.parse(compare_policies_split(fitJsonl, tr.jsonl))
    const pRow = rowSplit.holdout_evaluation.policies.find(p => p.policy_id === pid)
    const predMs = Number(pRow.latency_p95_ms)
    // Cross-check against independent event-time oracle (no self-reference)
    const oracle = independentEventTimeOracle(tr.record, pid, b)
    assert.equal(predMs, oracle.wait_ms, `oracle wait mismatch on ${pid} ${tr.scenario_id}#${tr.repeat_index}`)
    assert.equal(pRow.late_evidence, oracle.late_citations, `oracle late mismatch on ${pid} ${tr.scenario_id}#${tr.repeat_index}`)
    assert.equal(pRow.ready_claims, oracle.ready_claims, `oracle ready mismatch on ${pid} ${tr.scenario_id}#${tr.repeat_index}`)
    assert.equal(pRow.blocked_claims, oracle.blocked_claims, `oracle blocked mismatch on ${pid} ${tr.scenario_id}#${tr.repeat_index}`)
    oracleMatchedCount++
    return {
      scenario_id: tr.scenario_id,
      repeat_index: tr.repeat_index,
      budget_ms: b,
      ms: predMs,
    }
  })
}

const frozenPredWait2000 = baselineTrials.map(tr => {
  const pRow = JSON.parse(compare_policies(tr.jsonl)).policies.find(p => p.policy_id === 'fixed_wait_2000ms')
  return {
    scenario_id: tr.scenario_id,
    repeat_index: tr.repeat_index,
    budget_ms: 2000,
    ms: Number(pRow.latency_p95_ms),
  }
})
const predictionsFrozenAt = new Date().toISOString()

// 3. Execute remaining 4 live policies AFTER predictions are frozen
const liveByPolicy = { immediate_answer: baselineTrials }
for (const pid of executedPolicies) {
  if (pid === 'immediate_answer') continue
  const trials = []
  for (const sp of evalSpecs) {
    trials.push(await runStagedTrial(sp, pid, frozenP90BudgetMs))
  }
  liveByPolicy[pid] = trials
}

// 4. Audit executed runs and compute paired prediction-vs-execution metrics
const executedSummary = {}
const offlineVsLive = {}
for (const pid of executedPolicies) {
  const trials = liveByPolicy[pid]
  const b = budgetForPolicy(pid)
  const batchJsonl = trials.map(t => t.jsonl).join('\n')
  const aud = JSON.parse(audit_publishable(batchJsonl))
  const late = aud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0
  const covBps = Math.round((aud.provenance.verified_citations * 10000) / aud.provenance.total_citations)
  const claimInfo = JSON.parse(compare_policies(batchJsonl)).policies.find(p => p.policy_id === 'immediate_answer')

  const obsRecords = trials.map(t => ({
    scenario_id: t.scenario_id,
    repeat_index: t.repeat_index,
    budget_ms: b,
    ms: t.waitMs,
  }))
  const paired = computePairedPolicyMetrics({
    predictedRecords: frozenPredByPolicy[pid],
    observedRecords: obsRecords,
  })

  // Assert exact statistical formulas (never brittle wall-clock milliseconds)
  const expectedMax = Math.max(...paired.pairs.map(p => Math.abs(p.predicted_ms - p.observed_ms)))
  const expectedMean = Math.round((paired.pairs.reduce((s, p) => s + Math.abs(p.predicted_ms - p.observed_ms), 0) / paired.pairs.length) * 100) / 100
  assert.equal(paired.max_paired_abs_delta_ms, expectedMax)
  assert.equal(paired.mean_paired_abs_delta_ms, expectedMean)
  assert.equal(paired.quantile_p50_delta_ms, paired.predicted_p50_ms - paired.observed_p50_ms)
  assert.equal(paired.quantile_p95_delta_ms, paired.predicted_p95_ms - paired.observed_p95_ms)
  for (const pr of paired.pairs) {
    assert.equal(pr.abs_delta_ms, Math.abs(pr.predicted_ms - pr.observed_ms))
  }

  const predCohort = pickCohort(pid)
  executedSummary[pid] = {
    trials: evalSpecs.length,
    budget_ms: b,
    verdict: aud.verdict,
    late_citations: late,
    total_citations: aud.provenance.total_citations,
    coverage_bps: covBps,
    ready_claims: claimInfo.ready_claims,
    blocked_claims: claimInfo.blocked_claims,
    observed_p50_ms: paired.observed_p50_ms,
    observed_p95_ms: paired.observed_p95_ms,
    observed_max_ms: Math.max(...obsRecords.map(x => x.ms)),
  }

  offlineVsLive[pid] = {
    executed: true,
    budget_ms: b,
    sample_count: paired.sample_count,
    predicted_late: predCohort.late_evidence,
    observed_late: late,
    coverage_bps: predCohort.evidence_coverage_bps,
    abstention_rate_bps: predCohort.abstention_rate_bps,
    ready_claims: predCohort.ready_claims,
    blocked_claims: predCohort.blocked_claims,
    observed_ready_claims: claimInfo.ready_claims,
    observed_blocked_claims: claimInfo.blocked_claims,
    rescued_claims: predCohort.rescued_claims,
    predicted_p50_ms: paired.predicted_p50_ms,
    predicted_p95_ms: paired.predicted_p95_ms,
    observed_p50_ms: paired.observed_p50_ms,
    observed_p95_ms: paired.observed_p95_ms,
    quantile_p50_delta_ms: paired.quantile_p50_delta_ms,
    quantile_p95_delta_ms: paired.quantile_p95_delta_ms,
    max_paired_abs_delta_ms: paired.max_paired_abs_delta_ms,
    mean_paired_abs_delta_ms: paired.mean_paired_abs_delta_ms,
    projected_verdict: predCohort.projected_verdict,
    observed_verdict: aud.verdict,
    pairs: paired.pairs,
  }
}

// 5. Explicitly retain an unexecuted policy group (all observed/delta fields strictly null)
const unexecPaired = computePairedPolicyMetrics({
  predictedRecords: frozenPredWait2000,
  observedRecords: null,
})
const predWait2000Cohort = pickCohort('fixed_wait_2000ms')
assert.equal(unexecPaired.observed_p50_ms, null)
assert.equal(unexecPaired.observed_p95_ms, null)
assert.equal(unexecPaired.max_paired_abs_delta_ms, null)
assert.equal(unexecPaired.mean_paired_abs_delta_ms, null)
offlineVsLive.fixed_wait_2000ms = {
  executed: false,
  budget_ms: 2000,
  sample_count: unexecPaired.sample_count,
  predicted_late: predWait2000Cohort.late_evidence,
  observed_late: null,
  coverage_bps: predWait2000Cohort.evidence_coverage_bps,
  abstention_rate_bps: predWait2000Cohort.abstention_rate_bps,
  ready_claims: predWait2000Cohort.ready_claims,
  blocked_claims: predWait2000Cohort.blocked_claims,
  observed_ready_claims: null,
  observed_blocked_claims: null,
  rescued_claims: predWait2000Cohort.rescued_claims,
  predicted_p50_ms: unexecPaired.predicted_p50_ms,
  predicted_p95_ms: unexecPaired.predicted_p95_ms,
  observed_p50_ms: null,
  observed_p95_ms: null,
  quantile_p50_delta_ms: null,
  quantile_p95_delta_ms: null,
  max_paired_abs_delta_ms: null,
  mean_paired_abs_delta_ms: null,
  projected_verdict: predWait2000Cohort.projected_verdict,
  observed_verdict: null,
  pairs: null,
}

// 6. Explicitly retain unsimulatable group (`timeout_then_retry_500ms`)
const retryPred = pickCohort('timeout_then_retry_500ms')
const unsimulatableGroups = {
  timeout_then_retry_500ms: {
    epistemic_class: retryPred.epistemic_class,
    projected_verdict: retryPred.projected_verdict,
    executed: false,
    observed_late: null,
    max_paired_abs_delta_ms: null,
    reason: 'retry_outcome_and_latency_unverifiable_from_passive_logs',
  },
}

const summary = {
  ok: true,
  integration_kind: 'self_built_offline_async_producer',
  descriptive_only: true,
  independent_third_party_adoption: 0,
  model_answer_correctness_claimed: false,
  predictions_frozen_before_live_wait_execution: true,
  predictions_frozen_at: predictionsFrozenAt,
  oracle_checks_matched: oracleMatchedCount,
  fit_batch_trials: fitSpecs.length,
  eval_batch_trials: evalSpecs.length,
  frozen_p90_budget_ms: frozenP90BudgetMs,
  temporal_non_overlap: true,
  statistical_independence_proven: false,
  scheduling_noise_note: 'Independent timed executions include OS timer jitter and Node.js event-loop scheduling noise; deviations cannot be attributed solely to the algorithm.',
  executed: executedSummary,
  offline_vs_live: offlineVsLive,
  unsimulatable_groups: unsimulatableGroups,
  unpredictable_reasons: [
    'os_timer_jitter_and_event_loop_scheduling',
    'retry_outcome_and_latency_unverifiable_from_passive_logs',
    'live_network_tail_latency_not_modeled_offline',
    'small_synthetic_trial_count_descriptive_only',
  ],
}
mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/staged_async_prediction.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

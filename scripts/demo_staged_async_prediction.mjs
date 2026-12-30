// Real staged async dual-tool delivery experiment (Phase C):
// 1. Runs an earlier 4-trial `fit` batch to freeze a chronological P90 budget via
//    `compare_policies_split` (NEVER tuned against the eval set).
// 2. Executes `immediate_answer` on an 8-scenario matrix covering:
//      first_early (x2), simultaneous (x1), budget_timeout (x1),
//      reversed_order (x2), atomic_multi_evidence (x2).
// 3. FREEZES `frozen_p90_budget_ms` and per-scenario predictions BEFORE running
//    any of the 4 wait policies.
// 4. Actually executes ALL 5 live policies and outputs per-scenario predicted vs
//    observed late citations, ready/blocked claims, budget headroom, signed/abs
//    timing deltas, and per-scenario verdict confusion matrix (strictly from
//    single-row audits — NEVER inferred from batch verdict).
// 5. Supports `--rounds N` (default 1 in CI) to report multi-round distributions
//    without locking brittle wall-clock milliseconds.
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

const roundsArgIdx = process.argv.indexOf('--rounds')
const ROUNDS = roundsArgIdx >= 0 ? Math.max(1, Math.min(5, Number(process.argv[roundsArgIdx + 1]) || 1)) : 1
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
  return {scenario_id, repeat_index, record, jsonl: JSON.stringify(record), waitMs}
}

const fitSpecs = [0, 1, 2, 3].map(i => ({
  scenario_id: 'fit_baseline', repeat_index: i, aDelay: 120, bDelay: 420, atomicClaim: false,
}))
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
const executedPolicies = [
  'immediate_answer',
  'wait_first_delivery_280ms',
  'fixed_wait_500ms',
  'percentile_budget_p90',
  'wait_all_required',
]

async function runOneRound() {
  const fitTrials = []
  for (const sp of fitSpecs) fitTrials.push(await runStagedTrial(sp, 'immediate_answer'))
  const fitJsonl = fitTrials.map(t => t.jsonl).join('\n')
  await sleep(50)

  const baselineTrials = []
  for (const sp of evalSpecs) baselineTrials.push(await runStagedTrial(sp, 'immediate_answer'))
  const baselineJsonl = baselineTrials.map(t => t.jsonl).join('\n')

  const splitOffline = JSON.parse(compare_policies_split(fitJsonl, baselineJsonl))
  assert.equal(splitOffline.holdout_evaluation.split_independent, true)
  assert.equal(splitOffline.holdout_evaluation.temporal_non_overlap, true)
  assert.equal(splitOffline.holdout_evaluation.statistical_independence_proven, false)
  const frozenP90BudgetMs = Number(splitOffline.holdout_evaluation.frozen_p90_budget_ms)
  const pickCohort = id => splitOffline.holdout_evaluation.policies.find(p => p.policy_id === id)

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
  const frozenPredByPolicy = {}
  const frozenDetailByPolicy = {}
  for (const pid of executedPolicies) {
    const b = budgetForPolicy(pid)
    const detailMap = new Map()
    frozenPredByPolicy[pid] = baselineTrials.map(tr => {
      const rowSplit = JSON.parse(compare_policies_split(fitJsonl, tr.jsonl))
      const pRow = rowSplit.holdout_evaluation.policies.find(p => p.policy_id === pid)
      const predMs = Number(pRow.latency_p95_ms)
      const oracle = independentEventTimeOracle(tr.record, pid, b)
      assert.equal(predMs, oracle.wait_ms)
      assert.equal(pRow.late_evidence, oracle.late_citations)
      assert.equal(pRow.ready_claims, oracle.ready_claims)
      assert.equal(pRow.blocked_claims, oracle.blocked_claims)
      oracleMatchedCount++
      const pairKey = `${tr.scenario_id}#${tr.repeat_index}`
      detailMap.set(pairKey, {
        predicted_late: pRow.late_evidence,
        predicted_ready_claims: pRow.ready_claims,
        predicted_blocked_claims: pRow.blocked_claims,
        predicted_verdict: pRow.projected_verdict,
      })
      return {scenario_id: tr.scenario_id, repeat_index: tr.repeat_index, budget_ms: b, ms: predMs}
    })
    frozenDetailByPolicy[pid] = detailMap
  }

  const frozenPredWait2000 = baselineTrials.map(tr => {
    const pRow = JSON.parse(compare_policies(tr.jsonl)).policies.find(p => p.policy_id === 'fixed_wait_2000ms')
    return {scenario_id: tr.scenario_id, repeat_index: tr.repeat_index, budget_ms: 2000, ms: Number(pRow.latency_p95_ms)}
  })
  const predictionsFrozenAt = new Date().toISOString()

  const liveByPolicy = {immediate_answer: baselineTrials}
  for (const pid of executedPolicies) {
    if (pid === 'immediate_answer') continue
    const trials = []
    for (const sp of evalSpecs) trials.push(await runStagedTrial(sp, pid, frozenP90BudgetMs))
    liveByPolicy[pid] = trials
  }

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

    const obsByKey = new Map()
    const obsRecords = trials.map(t => {
      const k = `${t.scenario_id}#${t.repeat_index}`
      const singleAud = JSON.parse(audit_publishable(t.jsonl))
      const singleClaims = JSON.parse(compare_policies(t.jsonl)).policies.find(p => p.policy_id === 'immediate_answer')
      obsByKey.set(k, {
        observed_late: singleAud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0,
        observed_ready_claims: singleClaims.ready_claims,
        observed_blocked_claims: singleClaims.blocked_claims,
        observed_verdict: singleAud.verdict,
      })
      return {scenario_id: t.scenario_id, repeat_index: t.repeat_index, budget_ms: b, ms: t.waitMs}
    })

    const paired = computePairedPolicyMetrics({predictedRecords: frozenPredByPolicy[pid], observedRecords: obsRecords})
    const expectedMax = Math.max(...paired.pairs.map(p => Math.abs(p.predicted_ms - p.observed_ms)))
    const expectedMean = Math.round((paired.pairs.reduce((s, p) => s + Math.abs(p.predicted_ms - p.observed_ms), 0) / paired.pairs.length) * 100) / 100
    assert.equal(paired.max_paired_abs_delta_ms, expectedMax)
    assert.equal(paired.mean_paired_abs_delta_ms, expectedMean)

    const confusion = {pred_go_obs_go: 0, pred_go_obs_hold: 0, pred_hold_obs_go: 0, pred_hold_obs_hold: 0}
    const enrichedPairs = paired.pairs.map(pr => {
      const pd = frozenDetailByPolicy[pid].get(pr.pair_key)
      const od = obsByKey.get(pr.pair_key)
      if (pd.predicted_verdict === 'GO' && od.observed_verdict === 'GO') confusion.pred_go_obs_go++
      else if (pd.predicted_verdict === 'GO' && od.observed_verdict === 'HOLD') confusion.pred_go_obs_hold++
      else if (pd.predicted_verdict === 'HOLD' && od.observed_verdict === 'GO') confusion.pred_hold_obs_go++
      else confusion.pred_hold_obs_hold++
      return {
        ...pr,
        policy_id: pid,
        signed_delta_ms: pr.observed_ms - pr.predicted_ms,
        predicted_budget_headroom_ms: pr.budget_ms - pr.predicted_ms,
        observed_budget_headroom_ms: pr.budget_ms - pr.observed_ms,
        predicted_late: pd.predicted_late,
        observed_late: od.observed_late,
        predicted_ready_claims: pd.predicted_ready_claims,
        observed_ready_claims: od.observed_ready_claims,
        predicted_blocked_claims: pd.predicted_blocked_claims,
        observed_blocked_claims: od.observed_blocked_claims,
        predicted_verdict: pd.predicted_verdict,
        observed_verdict: od.observed_verdict,
      }
    })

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
      verdict_confusion: confusion,
      pairs: enrichedPairs,
    }
  }

  const unexecPaired = computePairedPolicyMetrics({predictedRecords: frozenPredWait2000, observedRecords: null})
  const predWait2000Cohort = pickCohort('fixed_wait_2000ms')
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
    verdict_confusion: null,
    pairs: null,
  }

  const retryPred = pickCohort('timeout_then_retry_500ms')
  return {
    predictions_frozen_at: predictionsFrozenAt,
    oracle_checks_matched: oracleMatchedCount,
    frozen_p90_budget_ms: frozenP90BudgetMs,
    executed: executedSummary,
    offline_vs_live: offlineVsLive,
    unsimulatable_groups: {
      timeout_then_retry_500ms: {
        epistemic_class: retryPred.epistemic_class,
        projected_verdict: retryPred.projected_verdict,
        executed: false,
        observed_late: null,
        max_paired_abs_delta_ms: null,
        reason: 'retry_outcome_and_latency_unverifiable_from_passive_logs',
      },
    },
  }
}

const roundsData = []
for (let r = 0; r < ROUNDS; r++) roundsData.push(await runOneRound())
const first = roundsData[0]

const multiRoundDist = {}
for (const pid of executedPolicies) {
  const maxDeltas = roundsData.map(rd => rd.offline_vs_live[pid].max_paired_abs_delta_ms)
  const lateDiffs = roundsData.map(rd => rd.offline_vs_live[pid].observed_late - rd.offline_vs_live[pid].predicted_late)
  multiRoundDist[pid] = {
    rounds: ROUNDS,
    observed_late_per_round: roundsData.map(rd => rd.offline_vs_live[pid].observed_late),
    predicted_late_per_round: roundsData.map(rd => rd.offline_vs_live[pid].predicted_late),
    late_diff_per_round: lateDiffs,
    max_paired_abs_delta_ms_per_round: maxDeltas,
  }
}

const summary = {
  ok: true,
  integration_kind: 'self_built_offline_async_producer',
  descriptive_only: true,
  independent_third_party_adoption: 0,
  model_answer_correctness_claimed: false,
  predictions_frozen_before_live_wait_execution: true,
  predictions_frozen_at: first.predictions_frozen_at,
  oracle_checks_matched: first.oracle_checks_matched,
  rounds: ROUNDS,
  fit_batch_trials: fitSpecs.length,
  eval_batch_trials: evalSpecs.length,
  frozen_p90_budget_ms: first.frozen_p90_budget_ms,
  temporal_non_overlap: true,
  statistical_independence_proven: false,
  scheduling_noise_note: 'Independent timed executions include OS timer jitter and Node.js event-loop scheduling noise; deviations cannot be attributed solely to the algorithm. Budgets are never tuned against the eval set.',
  executed: first.executed,
  offline_vs_live: first.offline_vs_live,
  multi_round_distribution: multiRoundDist,
  unsimulatable_groups: first.unsimulatable_groups,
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

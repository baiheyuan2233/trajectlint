// Real staged async dual-tool delivery experiment (Stage D):
// 1. Runs an earlier 4-trial `fit` batch to freeze a chronological budget via
//    `compare_policies_split`.
// 2. Waits past the fit window (`train_max < eval_min`) and executes an UNSEEN
//    6-trial evaluation batch covering:
//      - 2 normal-order 2-claim trials (Tool A ~120ms, Tool B ~440ms)
//      - 2 reversed-order 2-claim trials (Tool B ~120ms, Tool A ~440ms)
//      - 2 atomic single-claim (2-evidence) trials
//    across `no_wait`, `wait_first` (real Promise.race against BOTH tools + 280ms cap),
//    and `wait_all`.
// 3. Compares same-policy offline predictions (`immediate_answer`,
//    `wait_first_delivery_280ms`, `fixed_wait_500ms`, `wait_all_required`, and
//    frozen `percentile_budget_p90`) against live execution measurements.
// Note: small synthetic trial counts are descriptive only — NOT universal error claims.
import assert from 'node:assert/strict'
import {mkdirSync, writeFileSync} from 'node:fs'
import {
  audit_publishable,
  compare_policies,
  compare_policies_split,
} from '../_build/js/release/build/cmd/bridge/bridge.js'

const sleep = ms => new Promise(r => setTimeout(r, ms))
const pctNearestRank = (sorted, p) => {
  if (!sorted.length) return 0
  const rank = Math.ceil((sorted.length * p) / 100)
  return sorted[Math.max(0, Math.min(sorted.length - 1, rank - 1))]
}

async function runStagedTrial(trialSpec, mode) {
  const {id, aDelay, bDelay, atomicClaim} = trialSpec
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
      call_id: `a_${id}`, tool_name: 'stock_lookup', url: 'https://local.invalid/stock',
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
      call_id: `b_${id}`, tool_name: 'price_lookup', url: 'https://local.invalid/price',
      status: 'success', started_at: isoAt(startMs), finished_at: isoAt(finMs),
      execution_mode: 'async', delivered_at: isoAt(delMs), http_status: 200,
      content: 'Synthetic Tool B price payload exceeding sixty-four UTF-8 bytes cleanly.',
    }
  })()

  await bothStarted
  let ansMs
  if (mode === 'no_wait') {
    ansMs = elapsedMs()
  } else if (mode === 'wait_first') {
    // True race against BOTH tools so reversed arrival order wakes on whichever arrives first
    await Promise.race([toolAPromise, toolBPromise, sleep(280)])
    ansMs = elapsedMs()
  } else {
    await Promise.all([toolAPromise, toolBPromise])
    ansMs = elapsedMs()
  }

  const [a, b] = await Promise.all([toolAPromise, toolBPromise])
  const waitMs = Math.max(0, ansMs - userMs)
  const record = {
    id: `staged_${mode}_${id}`,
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
  return {jsonl: JSON.stringify(record), waitMs}
}

// 1. Fit batch (earlier time window, strictly disjoint from eval batch)
const fitSpecs = [0, 1, 2, 3].map(i => ({id: `fit_${i}`, aDelay: 120, bDelay: 420, atomicClaim: false}))
const fitTrials = []
for (const sp of fitSpecs) fitTrials.push(await runStagedTrial(sp, 'no_wait'))
const fitJsonl = fitTrials.map(t => t.jsonl).join('\n')
await sleep(50) // guarantee strict chronological gap: train_max < eval_min

// 2. Unseen live evaluation batch (6 mixed scenarios)
const evalSpecs = [
  {id: 'norm_0', aDelay: 120, bDelay: 440, atomicClaim: false},
  {id: 'norm_1', aDelay: 120, bDelay: 440, atomicClaim: false},
  {id: 'rev_0', aDelay: 440, bDelay: 120, atomicClaim: false},
  {id: 'rev_1', aDelay: 440, bDelay: 120, atomicClaim: false},
  {id: 'atom_0', aDelay: 120, bDelay: 440, atomicClaim: true},
  {id: 'atom_1', aDelay: 120, bDelay: 440, atomicClaim: true},
]

const modes = ['no_wait', 'wait_first', 'wait_all']
const executed = {}
for (const mode of modes) {
  const trials = []
  for (const sp of evalSpecs) trials.push(await runStagedTrial(sp, mode))
  const batchJsonl = trials.map(t => t.jsonl).join('\n')
  const aud = JSON.parse(audit_publishable(batchJsonl))
  const late = aud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0
  const covBps = Math.round((aud.provenance.verified_citations * 10000) / aud.provenance.total_citations)
  const waits = trials.map(t => t.waitMs).sort((x, y) => x - y)
  const claimInfo = JSON.parse(compare_policies(batchJsonl)).policies.find(p => p.policy_id === 'immediate_answer')
  executed[mode] = {
    trials: evalSpecs.length,
    verdict: aud.verdict,
    late_citations: late,
    total_citations: aud.provenance.total_citations,
    coverage_bps: covBps,
    ready_claims: claimInfo.ready_claims,
    blocked_claims: claimInfo.blocked_claims,
    observed_p50_ms: pctNearestRank(waits, 50),
    observed_p95_ms: pctNearestRank(waits, 95),
    observed_max_ms: waits[waits.length - 1],
    jsonl: batchJsonl,
  }
}

// 3. Offline same-policy predictions using frozen fit budget on unseen `no_wait` logs
const splitOffline = JSON.parse(compare_policies_split(fitJsonl, executed.no_wait.jsonl))
assert.equal(splitOffline.holdout_evaluation.split_independent, true)
assert.equal(splitOffline.holdout_evaluation.temporal_non_overlap, true)
assert.equal(splitOffline.holdout_evaluation.statistical_independence_proven, false)

const pick = id => splitOffline.holdout_evaluation.policies.find(p => p.policy_id === id)
const predNoWait = pick('immediate_answer')
const predWaitFirst = pick('wait_first_delivery_280ms')
const predWait500 = pick('fixed_wait_500ms')
const predWaitAll = pick('wait_all_required')
const predPct90 = pick('percentile_budget_p90')

// Honest structural assertions
assert.equal(executed.no_wait.verdict, 'HOLD')
assert.equal(executed.no_wait.late_citations, 12)
assert.equal(executed.wait_first.late_citations, 6)
assert.equal(executed.wait_first.ready_claims, 4) // 2 normal + 2 reversed; 2 atomic stay blocked
assert.equal(executed.wait_first.blocked_claims, 6) // 4 late single + 2 atomic
assert.equal(executed.wait_all.verdict, 'GO')
assert.equal(executed.wait_all.late_citations, 0)
assert.equal(predNoWait.late_evidence, executed.no_wait.late_citations)
assert.equal(predWaitFirst.late_evidence, executed.wait_first.late_citations)
assert.equal(predWaitFirst.ready_claims, executed.wait_first.ready_claims)
assert.equal(predWaitFirst.blocked_claims, executed.wait_first.blocked_claims)
assert.equal(predWaitAll.late_evidence, executed.wait_all.late_citations)
assert.equal(predWaitAll.projected_verdict, executed.wait_all.verdict)

const compareRow = (pred, live) => ({
  sample_count: live ? live.trials : evalSpecs.length,
  predicted_late: pred.late_evidence,
  observed_late: live ? live.late_citations : null,
  coverage_bps: pred.evidence_coverage_bps,
  abstention_rate_bps: pred.abstention_rate_bps,
  ready_claims: pred.ready_claims,
  blocked_claims: pred.blocked_claims,
  rescued_claims: pred.rescued_claims,
  predicted_p50_ms: Number(pred.latency_p50_ms),
  predicted_p95_ms: Number(pred.latency_p95_ms),
  observed_p50_ms: live ? live.observed_p50_ms : null,
  observed_p95_ms: live ? live.observed_p95_ms : null,
  latency_delta_p50_ms: live ? Number(pred.latency_p50_ms) - live.observed_p50_ms : null,
  latency_delta_p95_ms: live ? Number(pred.latency_p95_ms) - live.observed_p95_ms : null,
  worst_case_delta_ms: live ? Math.abs(Number(pred.latency_p95_ms) - live.observed_max_ms) : null,
  projected_verdict: pred.projected_verdict,
})

const summary = {
  ok: true,
  integration_kind: 'self_built_offline_async_producer',
  descriptive_only: true,
  independent_third_party_adoption: 0,
  model_answer_correctness_claimed: false,
  fit_batch_trials: fitSpecs.length,
  eval_batch_trials: evalSpecs.length,
  frozen_p90_budget_ms: Number(splitOffline.holdout_evaluation.frozen_p90_budget_ms),
  temporal_non_overlap: true,
  statistical_independence_proven: false,
  unreplayable_cases_excluded: 0,
  executed: Object.fromEntries(modes.map(m => [m, Object.fromEntries(Object.entries(executed[m]).filter(([k]) => k !== 'jsonl'))])),
  offline_vs_live: {
    immediate_answer: compareRow(predNoWait, executed.no_wait),
    wait_first_delivery_280ms: compareRow(predWaitFirst, executed.wait_first),
    fixed_wait_500ms: compareRow(predWait500, null),
    wait_all_required: compareRow(predWaitAll, executed.wait_all),
    percentile_budget_p90: compareRow(predPct90, null),
  },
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

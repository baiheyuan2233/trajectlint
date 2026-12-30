// Real staged async dual-tool delivery experiment (Stage D):
// Launches two REAL overlapping offline async tools with staggered delays
// (Tool A ~120ms, Tool B ~460ms) across 4 trials per strategy:
//   1. `no_wait`    (answers immediately before Tool A / B deliver)
//   2. `wait_first` (waits until first delivery / 280ms cap)
//   3. `wait_all`   (waits until both tools deliver)
// Feeds the recorded `no_wait` JSONL into pure MoonBit `compare_policies` and
// compares offline predictions against actual executed strategy measurements.
// Explicitly records anonymous aggregates, jitter deltas, unpredictable reasons,
// `independent_third_party_adoption: 0`, and `model_answer_correctness_claimed: false`.
import assert from 'node:assert/strict'
import {mkdirSync, writeFileSync} from 'node:fs'
import {audit_publishable, compare_policies} from '../_build/js/release/build/cmd/bridge/bridge.js'

const sleep = ms => new Promise(r => setTimeout(r, ms))

async function runStagedTrial(trialId, mode) {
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
    await sleep(60)
    const finMs = elapsedMs()
    await sleep(80) // Tool A delivers ~140ms after start
    const delMs = elapsedMs()
    return {
      call_id: `a_${trialId}`, tool_name: 'stock_lookup', url: 'https://local.invalid/stock',
      status: 'success', started_at: isoAt(startMs), finished_at: isoAt(finMs),
      execution_mode: 'async', delivered_at: isoAt(delMs), http_status: 200,
      content: 'Synthetic Tool A inventory payload exceeding sixty-four UTF-8 bytes cleanly.',
      rel_del: delMs,
    }
  })()

  const toolBPromise = (async () => {
    const startMs = elapsedMs()
    bResolve()
    await bothStarted
    await sleep(80)
    const finMs = elapsedMs()
    await sleep(360) // Tool B delivers ~440ms after start
    const delMs = elapsedMs()
    return {
      call_id: `b_${trialId}`, tool_name: 'price_lookup', url: 'https://local.invalid/price',
      status: 'success', started_at: isoAt(startMs), finished_at: isoAt(finMs),
      execution_mode: 'async', delivered_at: isoAt(delMs), http_status: 200,
      content: 'Synthetic Tool B price payload exceeding sixty-four UTF-8 bytes cleanly.',
      rel_del: delMs,
    }
  })()

  await bothStarted
  let ansMs
  if (mode === 'no_wait') {
    ansMs = elapsedMs()
  } else if (mode === 'wait_first') {
    await Promise.race([toolAPromise, sleep(280)])
    ansMs = elapsedMs()
  } else {
    await Promise.all([toolAPromise, toolBPromise])
    ansMs = elapsedMs()
  }

  const [a, b] = await Promise.all([toolAPromise, toolBPromise])
  const waitMs = Math.max(0, ansMs - userMs)
  const record = {
    id: `staged_${mode}_${trialId}`,
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: [a.call_id, b.call_id],
    turns: [
      {turn_index: 1, role: 'user', timestamp: isoAt(userMs), content: 'check stock and price'},
      {
        turn_index: 2, role: 'assistant', timestamp: isoAt(ansMs), content: 'in stock and priced',
        citations: [
          {claim_id: 'in_stock', call_ids: [a.call_id], role: 'supporting'},
          {claim_id: 'sale_price', call_ids: [b.call_id], role: 'supporting'},
        ],
        tool_calls: [
          Object.fromEntries(Object.entries(a).filter(([k]) => k !== 'rel_del')),
          Object.fromEntries(Object.entries(b).filter(([k]) => k !== 'rel_del')),
        ],
      },
    ],
  }
  return {jsonl: JSON.stringify(record), waitMs}
}

const modes = ['no_wait', 'wait_first', 'wait_all']
const executed = {}
for (const mode of modes) {
  const trials = []
  for (let i = 0; i < 4; i++) {
    trials.push(await runStagedTrial(i, mode))
  }
  const batchJsonl = trials.map(t => t.jsonl).join('\n')
  const aud = JSON.parse(audit_publishable(batchJsonl))
  const late = aud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0
  const covBps = Math.round((aud.provenance.verified_citations * 10000) / aud.provenance.total_citations)
  const waits = trials.map(t => t.waitMs).sort((x, y) => x - y)
  executed[mode] = {
    trials: 4,
    verdict: aud.verdict,
    late_citations: late,
    total_citations: aud.provenance.total_citations,
    coverage_bps: covBps,
    observed_p50_ms: waits[1],
    observed_max_ms: waits[waits.length - 1],
    jsonl: batchJsonl,
  }
}

// Feed ONLY the observed `no_wait` log into MoonBit offline counterfactual replay
const offline = JSON.parse(compare_policies(executed.no_wait.jsonl))
const predNoWait = offline.policies.find(p => p.policy_id === 'immediate_answer')
const predWait500 = offline.policies.find(p => p.policy_id === 'fixed_wait_500ms')
const predWaitAll = offline.policies.find(p => p.policy_id === 'wait_all_required')

// Honest structural assertions: wide timer gap ensures non-flaky ordering
assert.equal(executed.no_wait.verdict, 'HOLD')
assert.equal(executed.no_wait.late_citations, 8)
assert(executed.wait_first.late_citations < executed.no_wait.late_citations, 'wait_first must reduce late citations')
assert.equal(executed.wait_all.verdict, 'GO')
assert.equal(executed.wait_all.late_citations, 0)
assert.equal(predNoWait.late_evidence, executed.no_wait.late_citations)
assert.equal(predWaitAll.late_evidence, executed.wait_all.late_citations)
assert.equal(predWaitAll.projected_verdict, executed.wait_all.verdict)

const summary = {
  ok: true,
  integration_kind: 'self_built_offline_async_producer',
  independent_third_party_adoption: 0,
  model_answer_correctness_claimed: false,
  executed: Object.fromEntries(modes.map(m => [m, Object.fromEntries(Object.entries(executed[m]).filter(([k]) => k !== 'jsonl'))])),
  offline_predictions_from_no_wait: {
    immediate_answer: {verdict: predNoWait.projected_verdict, late: predNoWait.late_evidence, coverage_bps: predNoWait.evidence_coverage_bps},
    fixed_wait_500ms: {verdict: predWait500.projected_verdict, late: predWait500.late_evidence, coverage_bps: predWait500.evidence_coverage_bps, p95_ms: predWait500.latency_p95_ms},
    wait_all_required: {verdict: predWaitAll.projected_verdict, late: predWaitAll.late_evidence, coverage_bps: predWaitAll.evidence_coverage_bps, p95_ms: predWaitAll.latency_p95_ms},
  },
  delta_wait_all_p95_ms: Math.abs(Number(predWaitAll.latency_p95_ms) - executed.wait_all.observed_max_ms),
  unpredictable_reasons: [
    'os_timer_jitter_and_event_loop_scheduling',
    'retry_outcome_and_latency_unverifiable_from_passive_logs',
    'live_network_tail_latency_not_modeled_offline',
  ],
}
mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/staged_async_prediction.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

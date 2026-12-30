// Native regression incorporating all assertions from the 3dfa3a6 review gate/probe
// plus deterministic paired-metric counterexamples (JS + WasmGC parity).
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {
  compare_policies,
  replay_wait,
  replay_wait_partial,
} from '../_build/js/release/build/cmd/bridge/bridge.js'
import {createAudit} from './lab/engine.mjs'
import {computePairedPolicyMetrics} from './lib/paired_metrics.mjs'

const wasm = createAudit(readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm'))

function makeCase({stockDel, priceDel, citations, nextTurnMs = null, id = 'gate_demo'}) {
  const iso = ms => new Date(Date.UTC(2026, 11, 1) + ms).toISOString()
  const turns = [
    {turn_index: 1, role: 'user', timestamp: iso(0), content: '13 号商品有货吗？多少钱？'},
    {
      turn_index: 2, role: 'assistant', timestamp: iso(6000), content: '有货，售价 89 元。',
      citations,
      tool_calls: [
        {
          call_id: 'stock', tool_name: 'stock_lookup', url: 'https://shop.invalid/stock',
          started_at: iso(500), finished_at: iso(2000), execution_mode: 'async', delivered_at: iso(stockDel),
          status: 'success', http_status: 200,
          content: 'Synthetic inventory record for item 13. Available in warehouse A, with twelve units in stock.',
        },
        {
          call_id: 'price', tool_name: 'price_lookup', url: 'https://shop.invalid/price',
          started_at: iso(1500), finished_at: iso(3500), execution_mode: 'async', delivered_at: iso(priceDel),
          status: 'success', http_status: 200,
          content: 'Synthetic price record for item 13. Current retail price is CNY 89, effective for this month.',
        },
      ],
    },
  ]
  if (nextTurnMs !== null) {
    turns.push({turn_index: 3, role: 'user', timestamp: iso(6000 + nextTurnMs), content: 'next'})
  }
  return JSON.stringify({
    id, overall_status: 'success', unresolved_items: [], referenced_call_ids: ['stock', 'price'], turns,
  })
}

const twoDistinct = [
  {claim_id: 'in_stock', call_ids: ['stock'], role: 'supporting'},
  {claim_id: 'sale_price', call_ids: ['price'], role: 'supporting'},
]
const splitSameId = [
  {claim_id: 'in_stock', call_ids: ['stock'], role: 'supporting'},
  {claim_id: 'in_stock', call_ids: ['price'], role: 'supporting'},
]
const atomicOne = [{claim_id: 'in_stock', call_ids: ['stock', 'price'], role: 'supporting'}]

// 1. Wait cost single-counting ledger across partial, next_turn, zero-wait, JS & WasmGC parity
const gateCases = [
  ['partial', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct}), 100, 100, 100, 2, 'budget_exhausted'],
  ['partial', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct}), 500, 500, 500, 1, 'budget_exhausted'],
  ['partial', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct}), 2000, 2000, 0, 0, 'delivered_complete'],
  ['next1', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct, nextTurnMs: 1}), 500, 0, 0, 2, 'next_turn_interrupted'],
  ['next101', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct, nextTurnMs: 101}), 500, 100, 100, 2, 'next_turn_interrupted'],
  ['next141', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct, nextTurnMs: 141}), 500, 140, 140, 1, 'next_turn_interrupted'],
  ['next500', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct, nextTurnMs: 500}), 500, 499, 499, 1, 'next_turn_interrupted'],
  ['next501', makeCase({stockDel: 6140, priceDel: 8000, citations: twoDistinct, nextTurnMs: 501}), 500, 500, 500, 1, 'budget_exhausted'],
]

for (const [label, input, cap, expWait, expTo, expLate, expReason] of gateCases) {
  const old = JSON.parse(replay_wait(input))
  const r = JSON.parse(replay_wait_partial(input))
  const rWasm = wasm.replayPartial(input)
  assert.deepEqual(rWasm, r, `WasmGC parity failed on replay_wait_partial ${label}/${cap}`)
  const c = JSON.parse(compare_policies(input))
  const cWasm = wasm.comparePolicies(input)
  assert.deepEqual(cWasm, c, `WasmGC parity failed on compare_policies ${label}/${cap}`)

  assert.equal(old.wait_semantics, 'legacy_all_or_nothing')
  assert.equal(r.wait_semantics, 'partial_delivery')
  const p = r.policies.find(x => x.budget_ms === cap)
  const x = c.policies.find(y => y.policy_id === `fixed_wait_${cap}ms`)
  assert.equal(Number(p.wait_upper_ms), expWait, `${label}/${cap} wait_upper_ms`)
  assert.equal(Number(p.modeled_total_ms), expWait, `${label}/${cap} modeled_total_ms`)
  assert.equal(Number(p.timeout_cost_ms), expTo, `${label}/${cap} timeout_cost_ms`)
  assert.equal(Number(x.modeled_total_ms), expWait, `${label}/${cap} cmp modeled_total_ms`)
  assert.equal(Number(x.latency_p95_ms), expWait, `${label}/${cap} cmp latency_p95_ms`)
  assert.equal(Number(x.timeout_cost_ms), expTo, `${label}/${cap} cmp timeout_cost_ms`)
  assert.ok(Number(p.timeout_cost_ms) <= Number(p.modeled_total_ms))
  assert.equal(p.late_edges, expLate)
  assert.equal(x.late_evidence, expLate)
  assert.equal(p.extra_penalty_ms, '0')
  assert.equal(p.extra_penalty_unit, 'none')
  assert.equal(p[`${expReason}_count`], 1, `${label}/${cap} expected ${expReason}_count == 1`)
}

// 2. Logical claim atomicity: `split` == `atomic` across all policies
const splitIn = makeCase({stockDel: 6140, priceDel: 8000, citations: splitSameId})
const atomicIn = makeCase({stockDel: 6140, priceDel: 8000, citations: atomicOne})
const cSplit = JSON.parse(compare_policies(splitIn))
const cAtomic = JSON.parse(compare_policies(atomicIn))
for (const pid of ['wait_first_delivery_280ms', 'fixed_wait_500ms', 'delay_claim_on_partial_500ms', 'abstain_on_timeout_500ms']) {
  const ps = cSplit.policies.find(x => x.policy_id === pid)
  const pa = cAtomic.policies.find(x => x.policy_id === pid)
  assert.equal(ps.claim_boundary_contract, 'logical_claim_id_per_answer')
  assert.equal(ps.ready_claims, pa.ready_claims, `split vs atomic ready_claims mismatch on ${pid}`)
  assert.equal(ps.blocked_claims, pa.blocked_claims, `split vs atomic blocked_claims mismatch on ${pid}`)
  assert.equal(ps.deferred_claims, pa.deferred_claims, `split vs atomic deferred_claims mismatch on ${pid}`)
  assert.equal(ps.deferred_citations, pa.deferred_citations, `split vs atomic deferred_citations mismatch on ${pid}`)
  assert.equal(ps.pareto_optimal, pa.pareto_optimal, `split vs atomic pareto mismatch on ${pid}`)
}

// 3. `already` semantics: first already delivered before t_ans, second is +2000ms late
const alreadyIn = makeCase({stockDel: 2500, priceDel: 8000, citations: twoDistinct})
const cAlready = JSON.parse(compare_policies(alreadyIn))
const aWf = cAlready.policies.find(x => x.policy_id === 'wait_first_delivery_280ms')
assert.equal(aWf.wait_trigger_mode, 'first_new_late_delivery')
assert.equal(Number(aWf.modeled_total_ms), 280)
assert.equal(Number(aWf.timeout_cost_ms), 280)
assert.equal(aWf.budget_exhausted_count, 1)

// 4. Deterministic paired-metrics counterexample: [10, 100] vs [100, 10]
const ce = computePairedPolicyMetrics({
  predictedRecords: [
    {scenario_id: 's_a', repeat_index: 0, budget_ms: 280, ms: 10},
    {scenario_id: 's_b', repeat_index: 0, budget_ms: 280, ms: 100},
  ],
  observedRecords: [
    {scenario_id: 's_a', repeat_index: 0, budget_ms: 280, ms: 100},
    {scenario_id: 's_b', repeat_index: 0, budget_ms: 280, ms: 10},
  ],
})
assert.equal(ce.predicted_p95_ms, 100)
assert.equal(ce.observed_p95_ms, 100)
assert.equal(ce.quantile_p95_delta_ms, 0)
assert.equal(ce.max_paired_abs_delta_ms, 90)
assert.equal(ce.mean_paired_abs_delta_ms, 90)

// 5. Shuffled order produces identical paired metrics
const ceShuf = computePairedPolicyMetrics({
  predictedRecords: [
    {scenario_id: 's_b', repeat_index: 0, budget_ms: 280, ms: 100},
    {scenario_id: 's_a', repeat_index: 0, budget_ms: 280, ms: 10},
  ],
  observedRecords: [
    {scenario_id: 's_a', repeat_index: 0, budget_ms: 280, ms: 100},
    {scenario_id: 's_b', repeat_index: 0, budget_ms: 280, ms: 10},
  ],
})
assert.deepEqual(ceShuf, ce)

// 6. Duplicate key, missing pair, and mismatched budget MUST throw
assert.throws(() => computePairedPolicyMetrics({
  predictedRecords: [
    {scenario_id: 'dup', repeat_index: 0, budget_ms: 280, ms: 10},
    {scenario_id: 'dup', repeat_index: 0, budget_ms: 280, ms: 20},
  ],
  observedRecords: [{scenario_id: 'dup', repeat_index: 0, budget_ms: 280, ms: 10}],
}), /Duplicate pair_key/)

assert.throws(() => computePairedPolicyMetrics({
  predictedRecords: [
    {scenario_id: 's1', repeat_index: 0, budget_ms: 280, ms: 10},
    {scenario_id: 's2', repeat_index: 0, budget_ms: 280, ms: 20},
  ],
  observedRecords: [{scenario_id: 's1', repeat_index: 0, budget_ms: 280, ms: 10}],
}), /Missing observed pair/)

assert.throws(() => computePairedPolicyMetrics({
  predictedRecords: [{scenario_id: 's1', repeat_index: 0, budget_ms: 280, ms: 10}],
  observedRecords: [{scenario_id: 's1', repeat_index: 0, budget_ms: 500, ms: 10}],
}), /Mismatched budget_ms/)

// 7. Unexecuted group returns strictly null observed & delta fields
const unexec = computePairedPolicyMetrics({
  predictedRecords: [{scenario_id: 's1', repeat_index: 0, budget_ms: 2000, ms: 440}],
  observedRecords: null,
})
assert.equal(unexec.observed_p50_ms, null)
assert.equal(unexec.observed_p95_ms, null)
assert.equal(unexec.quantile_p50_delta_ms, null)
assert.equal(unexec.quantile_p95_delta_ms, null)
assert.equal(unexec.max_paired_abs_delta_ms, null)
assert.equal(unexec.mean_paired_abs_delta_ms, null)
assert.equal(unexec.pairs, null)

console.log(JSON.stringify({
  ok: true,
  ledger_cases: gateCases.length,
  wasm_js_parity: true,
  split_matches_atomic: true,
  already_trigger_mode: 'first_new_late_delivery',
  counterexample_p95_delta_ms: ce.quantile_p95_delta_ms,
  counterexample_max_paired_abs_delta_ms: ce.max_paired_abs_delta_ms,
  duplicate_missing_budget_errors: true,
  unexecuted_null_contract: true,
}))

// Offline randomized decision-tradeoff demonstration for PocketFlow:
// 1. Shows that a timing-valid (GO) static-answer trace can STILL report the
//    wrong value when delivered evidence changes (delivered + cited != used).
// 2. Runs a randomized synthetic price/stock scenario through the decision-snapshot
//    PocketFlow agent across:
//      - fault injection (`unfixed_no_wait`)
//      - partial wait (`wait_first_280ms` -> 50% completion, field-consistent)
//      - timeout deferral (`wait_first_280ms` tight timings -> 0% completion, HOLD)
//      - re-run with `wait_all_required` -> 100% completion, GO, field-consistent
// Outputs anonymized aggregate JSON to `_build/eval/pocketflow_decision_tradeoff.json`.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdirSync, writeFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {audit_publishable} from '../_build/js/release/build/cmd/bridge/bridge.js'

const dir = resolve('integration/external_pocketflow')
function findPython() {
  for (const bin of ['python3', 'python']) {
    const r = spawnSync(bin, ['--version'], {encoding: 'utf8'})
    if (!r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)) return bin
  }
  throw new Error('Python 3 not found')
}
const pyBin = findPython()

function runPf(policy, tag, scenario, budgetMs = null) {
  const args = ['-B', resolve(dir, 'agent_instrumented.py'), '--policy', policy, '--run-tag', tag, '--detailed', '--scenario-json', JSON.stringify(scenario)]
  if (budgetMs !== null) args.push('--budget-ms', String(budgetMs))
  const res = spawnSync(pyBin, args, {encoding: 'utf8'})
  if (res.status !== 0) throw new Error(`PocketFlow run failed (${policy}): ${res.stderr}`)
  return JSON.parse(res.stdout)
}

function checkFc(detail) {
  const code = `
import json, sys
sys.path.insert(0, ${JSON.stringify(dir)})
from field_consistency import check_claim_field_consistency
p = json.loads(sys.stdin.read())
print(json.dumps(check_claim_field_consistency(p['jsonl'], p['asserted_claims'])))
`
  const res = spawnSync(pyBin, ['-B', '-c', code], {
    input: JSON.stringify({jsonl: detail.jsonl, asserted_claims: detail.asserted_claims}),
    encoding: 'utf8',
  })
  if (res.status !== 0) throw new Error(`field_consistency failed: ${res.stderr}`)
  return JSON.parse(res.stdout)
}

// Part 1: Timing-valid static answer (delivered + cited, NOT used)
const staticDelivered = 137
const staticStaleTrace = JSON.parse(runPf('wait_all_required', 'static_demo', {
  item_id: 13, stock_status: 'in_stock', stock_units: 12, currency: 'CNY', price_amount: staticDelivered,
  stock_compute_ms: 20, stock_delivery_ms: 30, price_compute_ms: 20, price_delivery_ms: 30,
}).jsonl)
// Deliberately replace answer text with stale 89 while keeping valid timestamps and citations
staticStaleTrace.turns[1].content = 'Item 13 is in stock (12 units). Item 13 price is CNY 89.'
const staleJsonl = JSON.stringify(staticStaleTrace) + '\n'
const staleAudit = JSON.parse(audit_publishable(staleJsonl))
const staleFc = checkFc({
  jsonl: staleJsonl,
  asserted_claims: [
    {claim_id: 'in_stock', call_ids: ['pf_stock_static_demo'], item_id: 13, stock_status: 'in_stock', stock_units: 12},
    {claim_id: 'sale_price', call_ids: ['pf_price_static_demo'], item_id: 13, currency: 'CNY', price_amount: 89},
  ],
})
assert.equal(staleAudit.verdict, 'GO', 'timing audit alone passes stale static answer')
assert.equal(staleFc.ok, false, 'deterministic field checker catches stale 89 vs delivered 137')

// Part 2: Randomized synthetic scenario (no hardcoded price/units)
const randPrice = 100 + Math.floor(Math.random() * 800)
const randUnits = 1 + Math.floor(Math.random() * 50)
const randItemId = 20 + Math.floor(Math.random() * 70)
const baseScenario = {
  item_id: randItemId,
  stock_status: 'in_stock',
  stock_units: randUnits,
  currency: 'CNY',
  price_amount: randPrice,
  stock_compute_ms: 40,
  stock_delivery_ms: 50,
  price_compute_ms: 150,
  price_delivery_ms: 270,
}

const unfixed = runPf('unfixed_no_wait', 'd_unfixed', baseScenario)
const unfixedAud = JSON.parse(audit_publishable(unfixed.jsonl))
const unfixedFc = checkFc(unfixed)
assert.equal(unfixedAud.verdict, 'HOLD')
assert.equal(unfixedFc.ok, false)

const partial = runPf('wait_first_280ms', 'd_partial', baseScenario)
const partialAud = JSON.parse(audit_publishable(partial.jsonl))
const partialFc = checkFc(partial)
assert.equal(partialAud.verdict, 'GO')
assert.equal(partialFc.ok, true)
assert.equal(partial.task_completion_rate_bps, 5000)

const timeoutDeferred = runPf('wait_first_280ms', 'd_timeout', {
  ...baseScenario,
  stock_compute_ms: 180,
  stock_delivery_ms: 220,
  price_compute_ms: 180,
  price_delivery_ms: 260,
})
const timeoutAud = JSON.parse(audit_publishable(timeoutDeferred.jsonl))
assert.equal(timeoutAud.verdict, 'HOLD')
assert.equal(timeoutDeferred.task_completion_rate_bps, 0)
assert.equal(timeoutDeferred.abstention_rate_bps, 10000)

const rerunAll = runPf('wait_all_required', 'd_all', baseScenario)
const rerunAud = JSON.parse(audit_publishable(rerunAll.jsonl))
const rerunFc = checkFc(rerunAll)
assert.equal(rerunAud.verdict, 'GO')
assert.equal(rerunFc.ok, true)
assert.equal(rerunAll.task_completion_rate_bps, 10000)
assert.ok(rerunAll.answer.includes(`CNY ${randPrice}`))
assert.ok(rerunAll.answer.includes(`Item ${randItemId}`))

const summary = {
  ok: true,
  integration_kind: 'maintainer_instrumented_external_oss_example',
  independent_third_party_adoption: 0,
  checker_scope: 'demo_deterministic_structured_field_checker_not_general_fact_checking',
  part1_timing_valid_stale_answer: {
    strict_audit_verdict: staleAudit.verdict,
    field_consistency_ok: staleFc.ok,
    inconsistent_claims: staleFc.inconsistent_claims,
    lesson: 'delivered_and_cited_does_not_prove_used',
  },
  part2_randomized_decision_snapshot: {
    randomized_inputs_anonymous: true,
    unfixed_no_wait_fault_injection: {
      strict_audit_verdict: unfixedAud.verdict,
      field_consistency_ok: unfixedFc.ok,
      task_completion_rate_bps: unfixed.task_completion_rate_bps,
      abstention_rate_bps: unfixed.abstention_rate_bps,
      observed_wait_ms: unfixed.observed_wait_ms,
    },
    wait_first_280ms_partial: {
      strict_audit_verdict: partialAud.verdict,
      field_consistency_ok: partialFc.ok,
      task_completion_rate_bps: partial.task_completion_rate_bps,
      abstention_rate_bps: partial.abstention_rate_bps,
      observed_wait_ms: partial.observed_wait_ms,
    },
    timeout_deferred: {
      strict_audit_verdict: timeoutAud.verdict,
      task_completion_rate_bps: timeoutDeferred.task_completion_rate_bps,
      abstention_rate_bps: timeoutDeferred.abstention_rate_bps,
      observed_wait_ms: timeoutDeferred.observed_wait_ms,
    },
    wait_all_required_rerun: {
      strict_audit_verdict: rerunAud.verdict,
      field_consistency_ok: rerunFc.ok,
      task_completion_rate_bps: rerunAll.task_completion_rate_bps,
      abstention_rate_bps: rerunAll.abstention_rate_bps,
      observed_wait_ms: rerunAll.observed_wait_ms,
    },
  },
}

mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/pocketflow_decision_tradeoff.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

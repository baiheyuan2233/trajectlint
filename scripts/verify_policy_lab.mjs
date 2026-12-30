import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {example} from './lab/engine.mjs'
import {compare_policies} from '../_build/js/release/build/cmd/bridge/bridge.js'

const rows = [5000, 6200, 6800, 7600, 10500, 6400].map((at, i) => {
  const row = JSON.parse(example(at, i === 5 ? 'email' : 'timing'))
  row.id += '_' + i
  row.referenced_call_ids = row.referenced_call_ids.map(id => id + '_' + i)
  row.turns[1].citations.forEach(c => { c.call_ids = c.call_ids.map(id => id + '_' + i) })
  row.turns[1].tool_calls.forEach(c => { c.call_id += '_' + i; c.content += ' Trial ' + i })
  return JSON.stringify(row)
}).join('\n')

const raw = compare_policies(rows)
assert(raw.length > 0)
assert(!/order_demo|sample@trace\.invalid|shop\.invalid/.test(raw), 'raw markers leaked')
const rep = JSON.parse(raw)
assert.equal(rep.observed_verdict, 'HOLD')
assert.equal(rep.simulation_only, true)
assert(rep.pareto_frontier_ids.length >= 1)

// Check all 8 families exist
const families = new Set(rep.policies.map(p => p.family))
for (const fam of [
  'immediate_answer',
  'wait_first_delivery',
  'fixed_wait',
  'wait_all_required',
  'percentile_budget',
  'abstain_on_timeout',
  'delay_claim_on_partial',
  'timeout_then_retry',
]) {
  assert(families.has(fam), `missing family ${fam}`)
}
assert.equal(rep.wait_semantics, 'partial_delivery')
assert.deepEqual(rep.policies, rep.full_batch_evaluation.policies)
assert.deepEqual(rep.pareto_frontier_ids, rep.full_batch_evaluation.pareto_frontier_ids)

// Verify timeout_then_retry is ALWAYS unverifiable and never Pareto optimal
for (const p of rep.policies.filter(x => x.family === 'timeout_then_retry')) {
  assert.equal(p.epistemic_class, 'unverifiable_requires_rerun')
  assert.equal(p.projected_verdict, 'HOLD')
  assert.equal(p.pareto_optimal, false)
}

// Verify partial-claim deferral has >= coverage and <= abstention than full abstention at same budget
for (const cap of [500, 2000]) {
  const absP = rep.policies.find(p => p.policy_id === `abstain_on_timeout_${cap}ms`)
  const parP = rep.policies.find(p => p.policy_id === `delay_claim_on_partial_${cap}ms`)
  assert(parP.evidence_coverage_bps >= absP.evidence_coverage_bps)
  assert(parP.abstention_rate_bps <= absP.abstention_rate_bps)
}

// Verify privacy HOLD cannot be cleared by waiting
for (const p of rep.policies.filter(x => x.family === 'fixed_wait' || x.family === 'wait_all_required')) {
  assert.equal(p.projected_verdict, 'HOLD', `policy ${p.policy_id} must not clear email PII HOLD`)
}

// Independent Pareto dominance check over eligible verifiable policies (Int64 JSON fields are decimal strings)
const isEligible = p =>
  p.epistemic_class !== 'unverifiable_requires_rerun' &&
  (p.family !== 'percentile_budget' ||
    (p.evaluation_scope === 'holdout_eval' && p.budget_window_mode === 'chronological_holdout'))
const verifiable = rep.policies.filter(isEligible)
for (const p of verifiable) {
  const dom = verifiable.some(q =>
    q !== p &&
    q.residual_violations <= p.residual_violations &&
    BigInt(q.latency_p95_ms) <= BigInt(p.latency_p95_ms) &&
    BigInt(q.timeout_cost_ms) <= BigInt(p.timeout_cost_ms) &&
    q.abstention_rate_bps <= p.abstention_rate_bps &&
    (q.residual_violations < p.residual_violations ||
     BigInt(q.latency_p95_ms) < BigInt(p.latency_p95_ms) ||
     BigInt(q.timeout_cost_ms) < BigInt(p.timeout_cost_ms) ||
     q.abstention_rate_bps < p.abstention_rate_bps)
  )
  assert.equal(p.pareto_optimal, !dom, `Pareto mismatch for ${p.policy_id}`)
}

// Same-cohort parity check on a 2-day chronological batch
const d1 = JSON.parse(example(8000))
d1.id = 'coh_d1'
d1.referenced_call_ids = ['s1', 'p1']
d1.turns[1].citations[0].call_ids = ['s1']
d1.turns[1].citations[1].call_ids = ['p1']
d1.turns[1].tool_calls[0].call_id = 's1'
d1.turns[1].tool_calls[1].call_id = 'p1'
const d2 = JSON.parse(example(5000))
d2.id = 'coh_d2'
d2.referenced_call_ids = ['s2', 'p2']
d2.turns[0].timestamp = d2.turns[0].timestamp.replace('12-01', '12-02')
d2.turns[1].timestamp = d2.turns[1].timestamp.replace('12-01', '12-02')
d2.turns[1].citations[0].call_ids = ['s2']
d2.turns[1].citations[1].call_ids = ['p2']
d2.turns[1].tool_calls.forEach((c, idx) => {
  c.call_id = idx ? 'p2' : 's2'
  c.started_at = c.started_at.replace('12-01', '12-02')
  c.finished_at = c.finished_at.replace('12-01', '12-02')
  c.delivered_at = c.delivered_at.replace('12-01', '12-02')
})
const coh = JSON.parse(compare_policies(JSON.stringify(d1) + '\n' + JSON.stringify(d2)))
assert.equal(coh.holdout_evaluation.split_independent, true)
for (const bundle of [coh.full_batch_evaluation, coh.holdout_evaluation]) {
  const fixed = bundle.policies.find(p => p.policy_id === 'fixed_wait_2000ms')
  const pct = bundle.policies.find(p => p.policy_id === 'percentile_budget_p90')
  assert.equal(fixed.evaluation_scope, bundle.evaluation_scope)
  assert.equal(pct.evaluation_scope, bundle.evaluation_scope)
  assert.equal(fixed.eval_row_count, pct.eval_row_count)
  assert.equal(fixed.eval_answers, pct.eval_answers)
  assert.equal(fixed.eval_total_citations, pct.eval_total_citations)
  assert.equal(fixed.observed_verdict, pct.observed_verdict)
  assert.equal(fixed.latency_p99_ms, pct.latency_p99_ms)
}

// WasmGC parity check
const wasm = readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm')
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)), [])
const api = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports
function encode(text) {
  const buf = api.text_begin()
  for (const ch of text) api.text_push(buf, ch.codePointAt(0))
  return api.text_end(buf)
}
function decode(ref) {
  let out = ''
  for (let i = 0, n = api.text_length(ref); i < n; i++) out += String.fromCharCode(api.text_unit(ref, i))
  return out
}
assert.deepEqual(JSON.parse(decode(api.compare_policies(encode(rows)))), rep)

// CLI --compare-policies check
const dir = mkdtempSync(join(tmpdir(), 'tl-pol-'))
try {
  const f = join(dir, 'batch.jsonl')
  writeFileSync(f, rows + '\n', 'utf8')
  const res = spawnSync(process.execPath, ['cli.mjs', '--compare-policies', f], {encoding: 'utf8'})
  assert.equal(res.status, 1)
  const cliJson = JSON.parse(res.stdout)
  assert.deepEqual(cliJson.pareto_frontier_ids, rep.pareto_frontier_ids)
} finally {
  rmSync(dir, {recursive: true, force: true})
}

console.log(JSON.stringify({
  ok: true,
  wasm_js_parity: true,
  policy_count: rep.policies.length,
  families: [...families],
  pareto_frontier_ids: rep.pareto_frontier_ids,
  observed_p50_p95_p99_ms: [rep.observed_latency_p50_ms, rep.observed_latency_p95_ms, rep.observed_latency_p99_ms],
}))

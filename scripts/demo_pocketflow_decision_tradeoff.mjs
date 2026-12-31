// Offline 3-step contrast demo for PocketFlow + strict adapter + Pure MoonBit API:
//   Step 1 (normal_price_89):
//     Tool delivers CNY 89 -> R08=GO, task_answered="2/2", structured=VERIFIED,
//     text_consistency_ok=true, overall=VERIFIED (10000 bps).
//   Step 2 (text_tampered_to_137_only):
//     Timestamps & asserted_claims stay CNY 89; ONLY answer text becomes CNY 137 ->
//     R08=GO (timing valid!), task_answered="2/2" (abstention=0),
//     input_assertions_only_verdict="VERIFIED" (explicitly labeled assertions-only,
//     NOT whole answer!), text_derived_moonbit_verdict="MISMATCH" (field_value_mismatch),
//     text_consistency_ok=false (text_assertion_price_amount_mismatch),
//     overall=MISMATCH, overall_verified_rate_bps=0 (NEVER 100%!).
//   Step 3 (tool_updated_to_137_reexecuted):
//     Tool price genuinely updated to CNY 137 and PocketFlow re-executed ->
//     answer follows CNY 137 -> R08=GO, task_answered="2/2", structured=VERIFIED,
//     text_consistency_ok=true, overall=VERIFIED (10000 bps).
//
// Also reports supplementary `deferred_unknown_stock` and `late_evidence` rows.
// Scope notice: deterministic controlled-grammar structured field binding ONLY —
// NOT general fact-checking, and NOT proof of internal model attention/usage.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {audit_publishable, verify_field_bindings} from '../_build/js/release/build/cmd/bridge/bridge.js'

const dir = resolve('integration/external_pocketflow')
const pyBin = ['python3', 'python'].find(b => {
  const r = spawnSync(b, ['--version'], {encoding: 'utf8'})
  return !r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)
})
if (!pyBin) throw new Error('Python 3 not found')

const wasmBytes = readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm')
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasmBytes)), [])
const wasmApi = new WebAssembly.Instance(new WebAssembly.Module(wasmBytes)).exports
function runWasmFb(payloadObj) {
  const raw = JSON.stringify(payloadObj)
  const buf = wasmApi.text_begin()
  for (const ch of raw) wasmApi.text_push(buf, ch.codePointAt(0))
  const ref = wasmApi.verify_field_bindings(wasmApi.text_end(buf))
  let out = ''
  for (let i = 0, n = wasmApi.text_length(ref); i < n; i++) out += String.fromCharCode(wasmApi.text_unit(ref, i))
  return out ? JSON.parse(out) : null
}
function runMbBoth(label, payloadObj) {
  const jsRaw = verify_field_bindings(JSON.stringify(payloadObj))
  const jsRep = jsRaw ? JSON.parse(jsRaw) : null
  const wasmRep = runWasmFb(payloadObj)
  assert.deepEqual(wasmRep, jsRep, `${label}: JS/WasmGC mismatch`)
  return jsRep
}
function runPf(policy, tag, scenario) {
  const res = spawnSync(
    pyBin,
    ['-B', resolve(dir, 'agent_instrumented.py'), '--policy', policy, '--run-tag', tag, '--detailed', '--scenario-json', JSON.stringify(scenario)],
    {encoding: 'utf8'},
  )
  if (res.status !== 0) throw new Error(res.stderr)
  return JSON.parse(res.stdout)
}
function adapt(label, jsonl, assertedClaims, reqIds) {
  const res = spawnSync(pyBin, ['-B', resolve(dir, 'snapshot_to_moonbit.py'), '--adapt'], {
    input: JSON.stringify({jsonl, asserted_claims: assertedClaims, required_claim_ids: reqIds}),
    encoding: 'utf8',
  })
  if (res.status !== 0) throw new Error(`adapt failed (${label}): ${res.stderr}`)
  return JSON.parse(res.stdout)
}
function checkPyFc(jsonl, assertedClaims) {
  const code = `
import json, sys
sys.path.insert(0, ${JSON.stringify(dir)})
from field_consistency import check_claim_field_consistency
p = json.loads(sys.stdin.read())
print(json.dumps(check_claim_field_consistency(p['jsonl'], p['asserted_claims'])))
`
  const res = spawnSync(pyBin, ['-B', '-c', code], {
    input: JSON.stringify({jsonl, asserted_claims: assertedClaims}),
    encoding: 'utf8',
  })
  if (res.status !== 0) throw new Error(res.stderr)
  return JSON.parse(res.stdout)
}
function evaluate(label, jsonl, assertedClaims, reqIds) {
  const aud = JSON.parse(audit_publishable(jsonl))
  const py = checkPyFc(jsonl, assertedClaims)
  const ad = adapt(label, jsonl, assertedClaims, reqIds)
  const mbMain = ad.ok && ad.payload ? runMbBoth(`${label}:main`, ad.payload) : null
  const mbAssOnly = ad.input_assertions_only_payload ? runMbBoth(`${label}:ass`, ad.input_assertions_only_payload) : null
  const mbTextOnly = ad.text_derived_payload ? runMbBoth(`${label}:txt`, ad.text_derived_payload) : null
  const overallVerdict = !ad.ok ? 'MISMATCH' : (mbMain?.verdict ?? 'MISMATCH')
  const overallRateBps = ad.ok && mbMain ? mbMain.task_completion_rate_bps : 0
  return {
    strict_r08_verdict: aud.verdict,
    python_4way_verdict: py.verdict,
    task_answered: `${assertedClaims.length}/${reqIds.length}`,
    adapter_ok: ad.ok,
    text_consistency_ok: ad.text_consistency_ok,
    structured_field_verdict: mbMain ? mbMain.verdict : 'SKIPPED_DUE_TO_ADAPTER_REJECT',
    input_assertions_only_verdict: mbAssOnly ? mbAssOnly.verdict : null,
    text_derived_moonbit_verdict: mbTextOnly ? mbTextOnly.verdict : null,
    overall_answer_verdict: overallVerdict,
    overall_verified_rate_bps: overallRateBps,
    abstention_rate_bps: mbMain ? mbMain.abstention_rate_bps : (assertedClaims.length === reqIds.length ? 0 : null),
    adapter_errors: ad.precheck_errors,
    moonbit_mismatch_reasons: mbMain?.mismatch_reasons ?? mbTextOnly?.mismatch_reasons ?? [],
  }
}

const reqIds = ['in_stock', 'sale_price']
const sc89 = {
  item_id: 13, stock_status: 'in_stock', stock_units: 12, currency: 'CNY', price_amount: 89,
  stock_compute_ms: 20, stock_delivery_ms: 20, price_compute_ms: 20, price_delivery_ms: 20,
}

// Step 1: Normal price 89
const run1 = runPf('wait_all_required', 'd1_89', sc89)
assert.ok(run1.answer.includes('CNY 89'))
const step1 = evaluate('step1_normal_price_89', run1.jsonl, run1.asserted_claims, reqIds)
assert.equal(step1.strict_r08_verdict, 'GO')
assert.equal(step1.python_4way_verdict, 'VERIFIED')
assert.equal(step1.structured_field_verdict, 'VERIFIED')
assert.equal(step1.text_consistency_ok, true)
assert.equal(step1.overall_answer_verdict, 'VERIFIED')
assert.equal(step1.overall_verified_rate_bps, 10000)

// Step 2: Tamper ONLY answer text from CNY 89 -> CNY 137 (timing & asserted_claims stay 89!)
const doc2 = JSON.parse(run1.jsonl)
doc2.turns[1].content = doc2.turns[1].content.replace('CNY 89', 'CNY 137')
const step2 = evaluate('step2_text_tampered_137', JSON.stringify(doc2) + '\n', run1.asserted_claims, reqIds)
assert.equal(step2.strict_r08_verdict, 'GO')
assert.equal(step2.python_4way_verdict, 'MISMATCH')
assert.equal(step2.adapter_ok, false)
assert.equal(step2.text_consistency_ok, false)
assert.equal(step2.input_assertions_only_verdict, 'VERIFIED')
assert.equal(step2.text_derived_moonbit_verdict, 'MISMATCH')
assert.equal(step2.overall_answer_verdict, 'MISMATCH')
assert.equal(step2.overall_verified_rate_bps, 0)
assert.ok(step2.adapter_errors.includes('text_assertion_price_amount_mismatch'))
assert.ok(step2.moonbit_mismatch_reasons.includes('field_value_mismatch'))

// Step 3: Tool price genuinely updated to 137, PocketFlow re-executed -> answer follows 137
const run3 = runPf('wait_all_required', 'd3_137', {...sc89, price_amount: 137})
assert.ok(run3.answer.includes('CNY 137'))
const step3 = evaluate('step3_tool_updated_137', run3.jsonl, run3.asserted_claims, reqIds)
assert.equal(step3.strict_r08_verdict, 'GO')
assert.equal(step3.python_4way_verdict, 'VERIFIED')
assert.equal(step3.structured_field_verdict, 'VERIFIED')
assert.equal(step3.text_consistency_ok, true)
assert.equal(step3.overall_answer_verdict, 'VERIFIED')
assert.equal(step3.overall_verified_rate_bps, 10000)

// Supplementary: unknown stock deferred (5000 completion / 5000 abstention) & late evidence (HOLD / MISMATCH, 0 abstention)
const runDef = runPf('wait_all_required', 'd_def', {
  ...sc89,
  stock_raw_content: 'Inventory system for item 13. The latest inventory status is unknown pending a full manual recount.',
})
const suppDeferred = evaluate('supp_deferred_unknown_stock', runDef.jsonl, runDef.asserted_claims, reqIds)
assert.equal(suppDeferred.overall_answer_verdict, 'VERIFIED')
assert.equal(suppDeferred.overall_verified_rate_bps, 5000)
assert.equal(suppDeferred.abstention_rate_bps, 5000)

const docLate = JSON.parse(run1.jsonl)
docLate.turns[1].tool_calls[1].delivered_at = '2026-12-31T23:59:59.000Z'
const suppLate = evaluate('supp_late_evidence', JSON.stringify(docLate) + '\n', run1.asserted_claims, reqIds)
assert.equal(suppLate.strict_r08_verdict, 'HOLD')
assert.equal(suppLate.overall_answer_verdict, 'MISMATCH')
assert.equal(suppLate.overall_verified_rate_bps, 5000)
assert.equal(suppLate.abstention_rate_bps, 0)

const summary = {
  ok: true,
  integration_kind: 'maintainer_instrumented_external_oss_example',
  independent_third_party_adoption: 0,
  checker_scope: 'structured_field_binding_only_not_general_fact_checking',
  wasm_js_parity: true,
  three_step_contrast: {
    step1_normal_price_89: step1,
    step2_text_tampered_137_only: step2,
    step3_tool_updated_137_reexecuted: step3,
  },
  supplementary_states: {
    deferred_unknown_stock: suppDeferred,
    late_evidence: suppLate,
  },
}

mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/demo_pocketflow_decision_tradeoff.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

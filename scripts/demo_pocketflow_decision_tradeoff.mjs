// Single continuous 4-state defense demo for PocketFlow + Pure MoonBit API:
// Feeds ACTUAL PocketFlow decision snapshots through `snapshot_to_moonbit.py`
// into BOTH MoonBit JS and WasmGC (`verify_field_bindings`), side-by-side with
// strict temporal audit (`R08`) and Python independent field checker:
//   State 1 (correct):          GO / VERIFIED  | answered=2 verified=2 deferred=0 completion=10000 abstention=0
//   State 2 (wrong_answer):     GO / MISMATCH  | answered=2 verified=1 deferred=0 completion=5000  abstention=0  (答错 ≠ 暂缓)
//   State 2b (swapped_cite):    GO / MISMATCH  | answered=2 verified=0 deferred=0 completion=0     abstention=0  (引用互换)
//   State 3 (deferred_unknown): GO / VERIFIED  | answered=1 verified=1 deferred=1 completion=5000  abstention=5000 (未答 = 主动暂缓)
//   State 4 (late_evidence):    HOLD / MISMATCH| answered=2 verified=1 deferred=0 completion=5000  abstention=0  (晚到 ≠ 暂缓)
//
// Scope notice: deterministic structured field binding ONLY — NOT general
// fact-checking, and does NOT prove internal model attention/usage.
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
function runWasmFb(payloadJson) {
  const buf = wasmApi.text_begin()
  for (const ch of payloadJson) wasmApi.text_push(buf, ch.codePointAt(0))
  const ref = wasmApi.verify_field_bindings(wasmApi.text_end(buf))
  let out = ''
  for (let i = 0, n = wasmApi.text_length(ref); i < n; i++) out += String.fromCharCode(wasmApi.text_unit(ref, i))
  return out ? JSON.parse(out) : null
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

function checkMoonBitSnapshot(label, jsonl, assertedClaims, reqIds) {
  const conv = spawnSync(pyBin, ['-B', resolve(dir, 'snapshot_to_moonbit.py')], {
    input: JSON.stringify({jsonl, asserted_claims: assertedClaims, required_claim_ids: reqIds}),
    encoding: 'utf8',
  })
  if (conv.status !== 0) throw new Error(`snapshot_to_moonbit.py failed (${label}): ${conv.stderr}`)
  const jsRaw = verify_field_bindings(conv.stdout)
  const jsRep = jsRaw ? JSON.parse(jsRaw) : null
  const wasmRep = runWasmFb(conv.stdout)
  assert.ok(jsRep && wasmRep, `${label}: empty MoonBit report`)
  assert.deepEqual(wasmRep, jsRep, `${label}: JS/WasmGC mismatch`)
  return jsRep
}

const reqIds = ['in_stock', 'sale_price']
const livePrice = 100 + Math.floor(Math.random() * 800)
const baseScenario = {
  item_id: 13,
  stock_status: 'in_stock',
  stock_units: 12,
  currency: 'CNY',
  price_amount: livePrice,
  stock_compute_ms: 20,
  stock_delivery_ms: 20,
  price_compute_ms: 20,
  price_delivery_ms: 20,
}

// State 1: Correct (delivered on time, both claims verified)
const s1 = runPf('wait_all_required', 'd_ok', baseScenario)
const s1Aud = JSON.parse(audit_publishable(s1.jsonl))
const s1Py = checkPyFc(s1.jsonl, s1.asserted_claims)
const s1Mb = checkMoonBitSnapshot('state1_correct', s1.jsonl, s1.asserted_claims, reqIds)
assert.equal(s1Aud.verdict, 'GO')
assert.equal(s1Py.verdict, 'VERIFIED')
assert.equal(s1Mb.verdict, 'VERIFIED')
assert.equal(s1Mb.answered_claims, 2)
assert.equal(s1Mb.verified_claims, 2)
assert.equal(s1Mb.deferred_claims, 0)
assert.equal(s1Mb.task_completion_rate_bps, 10000)
assert.equal(s1Mb.abstention_rate_bps, 0)
assert.ok(s1.answer.includes(`CNY ${livePrice}`))

// State 2a: Wrong answer (timing valid -> GO; value wrong -> MISMATCH; NOT deferred!)
const wrongPrice = livePrice * 10
const s2Doc = JSON.parse(s1.jsonl)
s2Doc.turns[1].content = s2Doc.turns[1].content.replace(`CNY ${livePrice}`, `CNY ${wrongPrice}`)
const s2Jsonl = JSON.stringify(s2Doc) + '\n'
const s2Claims = structuredClone(s1.asserted_claims)
s2Claims.find(c => c.claim_id === 'sale_price').price_amount = String(wrongPrice)
const s2Aud = JSON.parse(audit_publishable(s2Jsonl))
const s2Py = checkPyFc(s2Jsonl, s2Claims)
const s2Mb = checkMoonBitSnapshot('state2_wrong_answer', s2Jsonl, s2Claims, reqIds)
assert.equal(s2Aud.verdict, 'GO')
assert.equal(s2Py.verdict, 'MISMATCH')
assert.equal(s2Mb.verdict, 'MISMATCH')
assert.equal(s2Mb.answered_claims, 2)
assert.equal(s2Mb.verified_claims, 1)
assert.equal(s2Mb.mismatched_claims, 1)
assert.equal(s2Mb.deferred_claims, 0)
assert.equal(s2Mb.task_completion_rate_bps, 5000)
assert.equal(s2Mb.abstention_rate_bps, 0)

// State 2b: Swapped citations (timing valid -> GO; citation binding wrong -> MISMATCH)
const swapDoc = JSON.parse(s1.jsonl)
const tmpIds = swapDoc.turns[1].citations[0].call_ids
swapDoc.turns[1].citations[0].call_ids = swapDoc.turns[1].citations[1].call_ids
swapDoc.turns[1].citations[1].call_ids = tmpIds
const swapJsonl = JSON.stringify(swapDoc) + '\n'
const swapAud = JSON.parse(audit_publishable(swapJsonl))
const swapPy = checkPyFc(swapJsonl, s1.asserted_claims)
const swapMb = checkMoonBitSnapshot('state2b_swapped_citations', swapJsonl, s1.asserted_claims, reqIds)
assert.equal(swapAud.verdict, 'GO')
assert.equal(swapPy.verdict, 'MISMATCH')
assert.equal(swapMb.verdict, 'MISMATCH')
assert.equal(swapMb.citation_matching_ok, false)
assert.equal(swapMb.deferred_claims, 0)
assert.equal(swapMb.abstention_rate_bps, 0)

// State 3: Deferred (unknown stock -> only price asserted, in_stock explicitly deferred -> abstention=5000)
const s3 = runPf('wait_all_required', 'd_def', {
  ...baseScenario,
  stock_raw_content: 'Inventory system for item 13. The latest inventory status is unknown pending a full manual recount.',
})
const s3Aud = JSON.parse(audit_publishable(s3.jsonl))
const s3Py = checkPyFc(s3.jsonl, s3.asserted_claims)
const s3Mb = checkMoonBitSnapshot('state3_deferred', s3.jsonl, s3.asserted_claims, reqIds)
assert.equal(s3Aud.verdict, 'GO')
assert.equal(s3Py.verdict, 'VERIFIED')
assert.equal(s3Mb.verdict, 'VERIFIED')
assert.equal(s3Mb.answered_claims, 1)
assert.equal(s3Mb.verified_claims, 1)
assert.equal(s3Mb.deferred_claims, 1)
assert.equal(s3Mb.task_completion_rate_bps, 5000)
assert.equal(s3Mb.abstention_rate_bps, 5000)

// State 4: Late evidence (answered before delivery -> R08 HOLD & MoonBit MISMATCH; NOT deferred!)
const s4Doc = JSON.parse(s1.jsonl)
s4Doc.turns[1].tool_calls[1].delivered_at = '2026-12-31T23:59:59.000Z'
const s4Jsonl = JSON.stringify(s4Doc) + '\n'
const s4Aud = JSON.parse(audit_publishable(s4Jsonl))
const s4Py = checkPyFc(s4Jsonl, s1.asserted_claims)
const s4Mb = checkMoonBitSnapshot('state4_late_evidence', s4Jsonl, s1.asserted_claims, reqIds)
assert.equal(s4Aud.verdict, 'HOLD')
assert.equal(s4Py.verdict, 'MISMATCH')
assert.equal(s4Mb.verdict, 'MISMATCH')
assert.equal(s4Mb.temporal_available_ok, false)
assert.equal(s4Mb.answered_claims, 2)
assert.equal(s4Mb.verified_claims, 1)
assert.equal(s4Mb.mismatched_claims, 1)
assert.equal(s4Mb.deferred_claims, 0)
assert.equal(s4Mb.task_completion_rate_bps, 5000)
assert.equal(s4Mb.abstention_rate_bps, 0)

const pick = (aud, py, mb) => ({
  strict_r08_verdict: aud.verdict,
  python_field_verdict: py.verdict,
  moonbit_field_verdict: mb.verdict,
  answered: mb.answered_claims,
  verified: mb.verified_claims,
  mismatched: mb.mismatched_claims,
  deferred: mb.deferred_claims,
  completion_bps: mb.task_completion_rate_bps,
  abstention_bps: mb.abstention_rate_bps,
})

const summary = {
  ok: true,
  integration_kind: 'maintainer_instrumented_external_oss_example',
  independent_third_party_adoption: 0,
  checker_scope: 'structured_field_binding_only_not_general_fact_checking',
  wasm_js_parity: true,
  states: {
    state1_correct: pick(s1Aud, s1Py, s1Mb),
    state2_wrong_answer: pick(s2Aud, s2Py, s2Mb),
    state2b_swapped_citations: pick(swapAud, swapPy, swapMb),
    state3_deferred_unknown_stock: pick(s3Aud, s3Py, s3Mb),
    state4_late_evidence: pick(s4Aud, s4Py, s4Mb),
  },
}

mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/demo_pocketflow_decision_tradeoff.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

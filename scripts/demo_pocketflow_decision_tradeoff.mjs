// Three-step offline decision-tradeoff demo for PocketFlow + Pure MoonBit API:
//   Step 1: Controlled tool price change drives answer change (GO + VERIFIED).
//   Step 2: Valid timestamps kept; ONLY answer text or citations tampered ->
//           strict temporal audit stays GO while MoonBit & Python field checks REJECT.
//   Step 3: Unknown stock status -> generator completes 1/2 (5000 bps), defers
//           in_stock with explicit reason, asserts valid price only.
// Scope notice: deterministic structured field binding ONLY — NOT general fact-checking.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdirSync, writeFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {audit_publishable, verify_field_bindings} from '../_build/js/release/build/cmd/bridge/bridge.js'

const dir = resolve('integration/external_pocketflow')
const pyBin = ['python3', 'python'].find(b => {
  const r = spawnSync(b, ['--version'], {encoding: 'utf8'})
  return !r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)
})
if (!pyBin) throw new Error('Python 3 not found')

function runPf(policy, tag, scenario) {
  const res = spawnSync(pyBin, ['-B', resolve(dir, 'agent_instrumented.py'), '--policy', policy, '--run-tag', tag, '--detailed', '--scenario-json', JSON.stringify(scenario)], {encoding: 'utf8'})
  if (res.status !== 0) throw new Error(res.stderr)
  return JSON.parse(res.stdout)
}

function checkPyFc(detail) {
  const code = `
import json, sys
sys.path.insert(0, ${JSON.stringify(dir)})
from field_consistency import check_claim_field_consistency
p = json.loads(sys.stdin.read())
print(json.dumps(check_claim_field_consistency(p['jsonl'], p['asserted_claims'])))
`
  const res = spawnSync(pyBin, ['-B', '-c', code], {input: JSON.stringify({jsonl: detail.jsonl, asserted_claims: detail.asserted_claims}), encoding: 'utf8'})
  if (res.status !== 0) throw new Error(res.stderr)
  return JSON.parse(res.stdout)
}

function buildMoonBitInput(doc, claims, reqTotal, overrides = {}) {
  const ans = doc.turns[1]
  const evidence = ans.tool_calls.map(tc => ({
    call_id: tc.call_id,
    status: tc.status,
    delivered_at: tc.delivered_at || '',
    fields: tc.tool_name.startsWith('stock')
      ? (overrides.stockFields || [])
      : (overrides.priceFields || []),
  }))
  const assertions = claims.map(c => ({
    claim_id: c.claim_id,
    call_ids: c.call_ids,
    expected_fields: c.claim_id === 'in_stock'
      ? [
          {key: 'item_id', type: 'int', value: c.item_id},
          {key: 'stock_status', type: 'enum', value: c.stock_status},
          {key: 'stock_units', type: 'int', value: c.stock_units},
        ]
      : [
          {key: 'item_id', type: 'int', value: c.item_id},
          {key: 'currency', type: 'enum', value: c.currency},
          {key: 'price_amount', type: 'decimal', value: String(c.price_amount)},
        ],
  }))
  return JSON.stringify({
    answer_at: ans.timestamp,
    required_claims_total: reqTotal,
    has_unparsed_factual_text: Boolean(overrides.hasUnparsed),
    citations: ans.citations || [],
    assertions,
    evidence,
  })
}

// Step 1: Tool price change drives answer change
const newPrice = 100 + Math.floor(Math.random() * 800)
const sc1 = {
  item_id: 13, stock_status: 'in_stock', stock_units: 12, currency: 'CNY', price_amount: newPrice,
  stock_compute_ms: 20, stock_delivery_ms: 20, price_compute_ms: 20, price_delivery_ms: 20,
}
const s1 = runPf('wait_all_required', 's1', sc1)
const s1Aud = JSON.parse(audit_publishable(s1.jsonl))
const s1PyFc = checkPyFc(s1)
const s1MbFc = JSON.parse(verify_field_bindings(buildMoonBitInput(JSON.parse(s1.jsonl), s1.asserted_claims, 2, {
  stockFields: [{key: 'item_id', type: 'int', value: 13}, {key: 'stock_status', type: 'enum', value: 'in_stock'}, {key: 'stock_units', type: 'int', value: 12}],
  priceFields: [{key: 'item_id', type: 'int', value: 13}, {key: 'currency', type: 'enum', value: 'CNY'}, {key: 'price_amount', type: 'decimal', value: String(newPrice)}],
})))
assert.equal(s1Aud.verdict, 'GO')
assert.equal(s1PyFc.verdict, 'VERIFIED')
assert.equal(s1MbFc.verdict, 'VERIFIED')
assert.ok(s1.answer.includes(`CNY ${newPrice}`))

// Step 2: Timing stays valid (GO), tamper answer text & swapped citations -> rejected
const s2TextDoc = JSON.parse(s1.jsonl)
s2TextDoc.turns[1].content = s2TextDoc.turns[1].content.replace(`CNY ${newPrice}`, `CNY ${newPrice}0`)
const s2TextAud = JSON.parse(audit_publishable(JSON.stringify(s2TextDoc) + '\n'))
const s2TextPyFc = checkPyFc({jsonl: JSON.stringify(s2TextDoc), asserted_claims: s1.asserted_claims})
assert.equal(s2TextAud.verdict, 'GO')
assert.equal(s2TextPyFc.verdict, 'MISMATCH')

const s2SwapDoc = JSON.parse(s1.jsonl)
const tmpIds = s2SwapDoc.turns[1].citations[0].call_ids
s2SwapDoc.turns[1].citations[0].call_ids = s2SwapDoc.turns[1].citations[1].call_ids
s2SwapDoc.turns[1].citations[1].call_ids = tmpIds
const s2SwapAud = JSON.parse(audit_publishable(JSON.stringify(s2SwapDoc) + '\n'))
const s2SwapPyFc = checkPyFc({jsonl: JSON.stringify(s2SwapDoc), asserted_claims: s1.asserted_claims})
const s2SwapMbFc = JSON.parse(verify_field_bindings(buildMoonBitInput(s2SwapDoc, s1.asserted_claims, 2, {
  stockFields: [{key: 'item_id', type: 'int', value: 13}, {key: 'stock_status', type: 'enum', value: 'in_stock'}, {key: 'stock_units', type: 'int', value: 12}],
  priceFields: [{key: 'item_id', type: 'int', value: 13}, {key: 'currency', type: 'enum', value: 'CNY'}, {key: 'price_amount', type: 'decimal', value: String(newPrice)}],
})))
assert.equal(s2SwapAud.verdict, 'GO')
assert.equal(s2SwapPyFc.verdict, 'MISMATCH')
assert.equal(s2SwapMbFc.verdict, 'MISMATCH')

// Step 3: Unknown stock -> reports valid price only, 1/2 completion (5000 bps)
const s3 = runPf('wait_all_required', 's3', {
  ...sc1,
  stock_raw_content: 'Inventory system for item 13. The latest inventory status is unknown pending a full manual recount.',
})
const s3Aud = JSON.parse(audit_publishable(s3.jsonl))
const s3PyFc = checkPyFc(s3)
const s3MbFc = JSON.parse(verify_field_bindings(buildMoonBitInput(JSON.parse(s3.jsonl), s3.asserted_claims, 2, {
  stockFields: [{key: 'item_id', type: 'int', value: 13}, {key: 'stock_status', type: 'unknown'}, {key: 'stock_units', type: 'unknown'}],
  priceFields: [{key: 'item_id', type: 'int', value: 13}, {key: 'currency', type: 'enum', value: 'CNY'}, {key: 'price_amount', type: 'decimal', value: String(newPrice)}],
})))
assert.equal(s3Aud.verdict, 'GO')
assert.equal(s3PyFc.verdict, 'VERIFIED')
assert.equal(s3MbFc.verdict, 'VERIFIED')
assert.equal(s3.required_claims_completed, 1)
assert.equal(s3.task_completion_rate_bps, 5000)
assert.equal(s3MbFc.task_completion_rate_bps, 5000)

const summary = {
  ok: true,
  integration_kind: 'maintainer_instrumented_external_oss_example',
  independent_third_party_adoption: 0,
  checker_scope: 'structured_field_binding_only_not_general_fact_checking',
  step1_price_drives_answer: {
    strict_audit_verdict: s1Aud.verdict,
    python_field_verdict: s1PyFc.verdict,
    moonbit_field_verdict: s1MbFc.verdict,
    task_completion_rate_bps: s1.task_completion_rate_bps,
  },
  step2_valid_timing_tampered_text_and_citations: {
    tampered_text_strict_audit: s2TextAud.verdict,
    tampered_text_python_field_verdict: s2TextPyFc.verdict,
    swapped_citation_strict_audit: s2SwapAud.verdict,
    swapped_citation_python_field_verdict: s2SwapPyFc.verdict,
    swapped_citation_moonbit_field_verdict: s2SwapMbFc.verdict,
  },
  step3_unknown_stock_partial_completion: {
    strict_audit_verdict: s3Aud.verdict,
    python_field_verdict: s3PyFc.verdict,
    moonbit_field_verdict: s3MbFc.verdict,
    deferred_claims: s3.deferred_claims,
    required_claims_completed: s3.required_claims_completed,
    required_claims_total: s3.required_claims_total,
    task_completion_rate_bps: s3.task_completion_rate_bps,
  },
}
mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/pocketflow_decision_tradeoff.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

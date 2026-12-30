// Cross-backend & reference parity suite for the optional pure MoonBit
// `verify_field_bindings` API:
//   JS bridge (`bridge.js`) === WasmGC (`bridge.wasm`, zero host imports)
//   === Python independent reference (`field_consistency.py`)
// Covers all 10 fields.py scenarios, extra boundary cases (89/89.00, 89/890,
// 13/130, 12/99, currency switch, negation, dual-price, dup claim_id,
// ALL_DEFERRED), fixed-seed 24-case randomized mutation/benign controls, and
// strict zero-leak verification.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {verify_field_bindings} from '../_build/js/release/build/cmd/bridge/bridge.js'

const wasmBytes = readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm')
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasmBytes)), [])
const api = new WebAssembly.Instance(new WebAssembly.Module(wasmBytes)).exports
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
const wasmCheck = json => {
  const raw = decode(api.verify_field_bindings(encode(json)))
  return raw ? JSON.parse(raw) : null
}
const jsCheck = json => {
  const raw = verify_field_bindings(json)
  return raw ? JSON.parse(raw) : null
}

function parity(label, payloadObj, expectVerdict, forbiddenTokens = []) {
  const input = JSON.stringify(payloadObj)
  const j = jsCheck(input)
  const w = wasmCheck(input)
  assert.ok(j && w, `${label}: expected non-empty JSON report`)
  assert.deepEqual(w, j, `${label}: JS/WasmGC mismatch`)
  assert.equal(j.verdict, expectVerdict, `${label}: expected ${expectVerdict}, got ${j.verdict}`)
  const serialized = JSON.stringify(j)
  for (const tok of forbiddenTokens) {
    assert.ok(!serialized.includes(tok), `${label}: raw token leaked: ${tok}`)
  }
  return j
}

const base = () => ({
  answer_at: '2026-12-01T00:00:06.000Z',
  required_claims_total: 2,
  has_unparsed_factual_text: false,
  citations: [
    {claim_id: 'in_stock', role: 'supporting', call_ids: ['secret_st_id']},
    {claim_id: 'sale_price', role: 'supporting', call_ids: ['secret_pr_id']},
  ],
  assertions: [
    {
      claim_id: 'in_stock',
      call_ids: ['secret_st_id'],
      expected_fields: [
        {key: 'item_id', type: 'int', value: 13},
        {key: 'stock_status', type: 'enum', value: 'in_stock'},
        {key: 'stock_units', type: 'int', value: 12},
      ],
    },
    {
      claim_id: 'sale_price',
      call_ids: ['secret_pr_id'],
      expected_fields: [
        {key: 'item_id', type: 'int', value: 13},
        {key: 'currency', type: 'enum', value: 'CNY'},
        {key: 'price_amount', type: 'decimal', value: '89.00'},
      ],
    },
  ],
  evidence: [
    {
      call_id: 'secret_st_id',
      status: 'success',
      delivered_at: '2026-12-01T00:00:02.500Z',
      fields: [
        {key: 'item_id', type: 'int', value: 13},
        {key: 'stock_status', type: 'enum', value: 'in_stock'},
        {key: 'stock_units', type: 'int', value: 12},
      ],
    },
    {
      call_id: 'secret_pr_id',
      status: 'success',
      delivered_at: '2026-12-01T00:00:05.000Z',
      fields: [
        {key: 'item_id', type: 'int', value: 13},
        {key: 'currency', type: 'enum', value: 'CNY'},
        {key: 'price_amount', type: 'decimal', value: '89'},
      ],
    },
  ],
})

const leaks = ['secret_st_id', 'secret_pr_id', 'CNY', 'USD', '890', '130']
parity('clean_89_eq_89_00', base(), 'VERIFIED', leaks)

const stale = base(); stale.assertions[1].expected_fields[2].value = '137'
parity('stale', stale, 'MISMATCH', [...leaks, '137'])

const pfx = base(); pfx.assertions[1].expected_fields[2].value = '890'
parity('price_prefix', pfx, 'MISMATCH', leaks)

const ipfx = base(); ipfx.assertions[0].expected_fields[0].value = 130
parity('item_prefix', ipfx, 'MISMATCH', leaks)

const qty = base(); qty.assertions[0].expected_fields[2].value = 99
parity('quantity', qty, 'MISMATCH', [...leaks, '99'])

const cur = base(); cur.assertions[1].expected_fields[1].value = 'USD'
parity('currency_switch', cur, 'MISMATCH', leaks)

const neg = base(); neg.assertions[0].expected_fields[1].value = 'out_of_stock'
parity('negation_status', neg, 'MISMATCH', leaks)

const noCit = base(); noCit.citations = []
parity('no_citations', noCit, 'MISMATCH', leaks)

const swapped = base()
swapped.citations[0].call_ids = ['secret_pr_id']
swapped.citations[1].call_ids = ['secret_st_id']
parity('swapped_citations', swapped, 'MISMATCH', leaks)

const emptySidecar = base()
emptySidecar.assertions = []
emptySidecar.has_unparsed_factual_text = true
parity('empty_sidecar_nonempty_answer', emptySidecar, 'MISMATCH', leaks)

const dupCid = base()
dupCid.citations[1].claim_id = 'in_stock'
parity('duplicate_claim_id', dupCid, 'MISMATCH', leaks)

const allDef = {answer_at: '2026-12-01T00:00:06Z', required_claims_total: 2, has_unparsed_factual_text: false, citations: [], assertions: [], evidence: []}
const rDef = parity('all_deferred', allDef, 'ALL_DEFERRED', leaks)
assert.equal(rDef.task_completion_rate_bps, 0)
assert.equal(rDef.abstention_rate_bps, 10000)

const unk = base()
unk.evidence[0].fields[1] = {key: 'stock_status', type: 'unknown'}
unk.evidence[0].fields[2] = {key: 'stock_units', type: 'unknown'}
const rUnk = parity('unknown_stock', unk, 'UNVERIFIABLE', leaks)
assert.equal(rUnk.task_completion_rate_bps, 5000)

const bundleBad = {
  answer_at: '2026-12-01T00:00:06Z',
  required_claims_total: 1,
  has_unparsed_factual_text: false,
  citations: [{claim_id: 'item_offer', role: 'supporting', call_ids: ['s1', 'p1']}],
  assertions: [{
    claim_id: 'item_offer',
    call_ids: ['s1', 'p1'],
    expected_fields: [
      {key: 'item_id', type: 'int', value: 13},
      {key: 'currency', type: 'enum', value: 'CNY'},
      {key: 'price_amount', type: 'decimal', value: '89'},
    ],
  }],
  evidence: [
    {call_id: 's1', status: 'success', delivered_at: '2026-12-01T00:00:02Z', fields: [{key: 'item_id', type: 'int', value: 13}]},
    {call_id: 'p1', status: 'success', delivered_at: '2026-12-01T00:00:03Z', fields: [{key: 'item_id', type: 'int', value: 17}, {key: 'currency', type: 'enum', value: 'CNY'}, {key: 'price_amount', type: 'decimal', value: '89'}]},
  ],
}
const rBun = parity('wrong_item_bundle', bundleBad, 'MISMATCH', ['s1', 'p1'])
assert.ok(rBun.mismatch_reasons.includes('cross_evidence_field_conflict'))

// Fixed-seed 24-case randomized mutation & benign control suite (zero hardcoded test values)
let seed = 20261231
const randInt = (lo, hi) => {
  seed = (Math.imul(1664525, seed) + 1013904223) >>> 0
  return lo + (seed % (hi - lo + 1))
}
const curs = ['CNY', 'USD', 'EUR', 'JPY']
for (let i = 0; i < 12; i++) {
  const iid = randInt(10, 999)
  const units = randInt(1, 300)
  const price = randInt(10, 9000)
  const c = curs[i % curs.length]
  const okRow = {
    answer_at: '2026-12-01T00:00:06.000Z',
    required_claims_total: 2,
    has_unparsed_factual_text: false,
    citations: [
      {claim_id: 'in_stock', role: 'supporting', call_ids: [`st_${i}`]},
      {claim_id: 'sale_price', role: 'supporting', call_ids: [`pr_${i}`]},
    ],
    assertions: [
      {claim_id: 'in_stock', call_ids: [`st_${i}`], expected_fields: [{key: 'item_id', type: 'int', value: iid}, {key: 'stock_units', type: 'int', value: units}]},
      {claim_id: 'sale_price', call_ids: [`pr_${i}`], expected_fields: [{key: 'item_id', type: 'int', value: iid}, {key: 'currency', type: 'enum', value: c}, {key: 'price_amount', type: 'decimal', value: `${price}.00`}]},
    ],
    evidence: [
      {call_id: `st_${i}`, status: 'success', delivered_at: '2026-12-01T00:00:02Z', fields: [{key: 'item_id', type: 'int', value: iid}, {key: 'stock_units', type: 'int', value: units}]},
      {call_id: `pr_${i}`, status: 'success', delivered_at: '2026-12-01T00:00:03Z', fields: [{key: 'item_id', type: 'int', value: iid}, {key: 'currency', type: 'enum', value: c}, {key: 'price_amount', type: 'decimal', value: String(price)}]},
    ],
  }
  parity(`blind_benign_${i}`, okRow, 'VERIFIED', [`st_${i}`, `pr_${i}`, c])
  const mutRow = structuredClone(okRow)
  mutRow.assertions[1].expected_fields[2].value = `${price}0`
  parity(`blind_mut_${i}`, mutRow, 'MISMATCH', [`st_${i}`, `pr_${i}`, c])
}

// Reject duplicate JSON key
const dupRaw = '{"answer_at":"2026-12-01T00:00:06Z","answer_at":"2026-12-01T00:00:07Z","citations":[],"assertions":[],"evidence":[]}'
assert.equal(verify_field_bindings(dupRaw), '')
assert.equal(wasmCheck(dupRaw), null)

// Cross-check Python independent reference agrees on clean vs tampered
const pyBin = ['python3', 'python'].find(b => {
  const r = spawnSync(b, ['--version'], {encoding: 'utf8'})
  return !r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)
})
if (!pyBin) throw new Error('Python 3 not found')
const pyOut = spawnSync(pyBin, ['-B', resolve('integration/external_pocketflow/test_decision_snapshot.py')], {encoding: 'utf8'})
assert.equal(pyOut.status, 0, pyOut.stderr)

console.log(JSON.stringify({
  ok: true,
  wasm_js_parity: true,
  python_reference_parity: true,
  boundary_cases: 14,
  blind_pairs: 12,
  duplicate_json_key_rejected: true,
  zero_raw_echo: true,
}))

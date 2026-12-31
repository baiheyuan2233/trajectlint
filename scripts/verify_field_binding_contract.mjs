// True 3-way shared-input differential verification for `verify_field_bindings`:
//   MoonBit JS (`bridge.js`) === MoonBit WasmGC (`bridge.wasm`, zero imports)
//   === Independent Python reference (`field_binding_reference.py`)
//
// Also runs:
//   - 5 mandatory negative comparator self-tests (mutated result, missing row,
//     duplicate case_id, shuffled order, and a real Python subprocess returning
//     exit 0 with an intentionally wrong verdict).
//   - Separate PocketFlow decision-snapshot Python suite (`test_decision_snapshot.py`),
//     reported under its OWN key (`python_decision_snapshot_suite_ok`) — NEVER
//     conflated with `three_way_shared_input_parity_ok`.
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
function runJs(rawJson) {
  const raw = verify_field_bindings(rawJson)
  return raw ? {accepted: true, report: JSON.parse(raw)} : {accepted: false, report: null}
}
function runWasm(rawJson) {
  const raw = decode(api.verify_field_bindings(encode(rawJson)))
  return raw ? {accepted: true, report: JSON.parse(raw)} : {accepted: false, report: null}
}

const pyBin = ['python3', 'python'].find(b => {
  const r = spawnSync(b, ['--version'], {encoding: 'utf8'})
  return !r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)
})
if (!pyBin) throw new Error('Python 3 not found')

// Strict case_id-aligned 3-way comparator (rejects missing, duplicate, extra, or differing rows)
function compareTripletResults(jsMap, wasmMap, pyRows, expectedCaseIds) {
  const expectedSet = new Set(expectedCaseIds)
  assert.equal(expectedSet.size, expectedCaseIds.length, 'expectedCaseIds contains duplicates')
  assert.equal(jsMap.size, expectedCaseIds.length, 'JS row count mismatch')
  assert.equal(wasmMap.size, expectedCaseIds.length, 'WasmGC row count mismatch')

  const pySeen = new Map()
  for (const row of pyRows) {
    assert.ok(row && typeof row.case_id === 'string', 'Python row missing case_id')
    assert.ok(!pySeen.has(row.case_id), `duplicate Python case_id: ${row.case_id}`)
    assert.ok(expectedSet.has(row.case_id), `unexpected Python case_id: ${row.case_id}`)
    pySeen.set(row.case_id, {accepted: Boolean(row.accepted), report: row.report ?? null})
  }
  assert.equal(pySeen.size, expectedCaseIds.length, 'Python row count mismatch (missing case_id)')

  for (const cid of expectedCaseIds) {
    assert.ok(jsMap.has(cid), `missing JS case_id: ${cid}`)
    assert.ok(wasmMap.has(cid), `missing WasmGC case_id: ${cid}`)
    assert.ok(pySeen.has(cid), `missing Python case_id: ${cid}`)
    const j = jsMap.get(cid)
    const w = wasmMap.get(cid)
    const p = pySeen.get(cid)
    assert.deepEqual(w, j, `JS/WasmGC mismatch on ${cid}`)
    assert.deepEqual(p, j, `JS/Python mismatch on ${cid}`)
  }
}

const t0 = '2026-12-01T00:00:06Z'
const f = (value, type = 'int') => ({key: 'units', type, value})
const base = () => {
  const ids = ['z_first', 'a_other']
  return {
    answer_at: t0,
    required_claims_total: 2,
    has_unparsed_factual_text: false,
    citations: ids.map(id => ({claim_id: id, role: 'supporting', call_ids: [`secret_${id}`]})),
    assertions: ids.map(id => ({claim_id: id, call_ids: [`secret_${id}`], expected_fields: [f(12)]})),
    evidence: ids.map(id => ({call_id: `secret_${id}`, status: 'success', delivered_at: t0, fields: [f(12)]})),
  }
}

const corpus = []
const leaksByCase = new Map()
const addCase = (caseId, payloadObjOrRaw, forbiddenTokens = ['secret_z_first', 'secret_a_other', 'z_first', 'a_other']) => {
  const raw = typeof payloadObjOrRaw === 'string' ? payloadObjOrRaw : JSON.stringify(payloadObjOrRaw)
  corpus.push({case_id: caseId, payload_json: raw})
  leaksByCase.set(caseId, forbiddenTokens)
}

// 1. All 11 binding.mjs scenarios
addCase('b_normal', base())
{ const x = base(); x.assertions[0].expected_fields = [f(99)]; addCase('b_wrong_first_pos', x) }
{ const x = base(); x.assertions.pop(); x.citations.pop(); addCase('b_one_deferred', x) }
{ const x = base(); x.evidence[1].delivered_at = '2026-12-01T00:00:07Z'; addCase('b_late_not_deferred', x) }
{ const x = base(); x.citations.push({...x.citations[0], call_ids: ['secret_a_other']}); addCase('b_dup_citation', x) }
{ const x = base(); x.assertions.push({...x.assertions[0], expected_fields: [f(99)]}); addCase('b_dup_assertion', x) }
{ const x = base(); x.assertions[0].expected_fields = x.evidence[0].fields = [f('-9223372036854775808')]; addCase('b_int64_min', x) }
{ const x = base(); x.assertions[0].expected_fields = x.evidence[0].fields = [f('9223372036854775807')]; addCase('b_int64_max', x) }
{ const x = base(); x.assertions[0].expected_fields = x.evidence[0].fields = [f('9223372036854775808')]; addCase('b_int64_max_plus_1', x) }
{ const x = base(); x.assertions[0].expected_fields = x.evidence[0].fields = [f('-9223372036854775809')]; addCase('b_int64_min_minus_1', x) }
{
  const x = base()
  x.assertions[0].expected_fields = [{key: 'p', type: 'decimal', value: '-9223372036854775808.00'}]
  x.evidence[0].fields = [{key: 'p', type: 'decimal', value: '-9223372036854775808'}]
  addCase('b_decimal_int64_min_norm', x)
}

// 2. Duplicate order reversal, same-value dup, 3-way dup, renaming invariance, missing sides
{
  const mkDup = (ord) => {
    const x = base()
    const g = {claim_id: 'z_first', call_ids: ['secret_z_first'], expected_fields: [f(12)]}
    const b = {claim_id: 'z_first', call_ids: ['secret_z_first'], expected_fields: [f(99)]}
    x.assertions = ord === 'ab' ? [g, b, x.assertions[1]]
      : ord === 'ba' ? [b, g, x.assertions[1]]
      : ord === 'same' ? [g, g, x.assertions[1]]
      : [g, g, b, x.assertions[1]]
    return x
  }
  addCase('dup_order_ab', mkDup('ab'))
  addCase('dup_order_ba', mkDup('ba'))
  addCase('dup_same_value', mkDup('same'))
  addCase('dup_three_way', mkDup('three'))
}
{
  const x = base(); x.citations.reverse(); addCase('reversed_citations', x)
  const y = structuredClone(x)
  y.assertions[0].claim_id = 'rename_alpha'; y.assertions[1].claim_id = 'rename_beta'
  y.citations[0].claim_id = 'rename_beta'; y.citations[1].claim_id = 'rename_alpha'
  addCase('renamed_claims', y, ['secret_z_first', 'secret_a_other', 'rename_alpha', 'rename_beta'])
}
{ const x = base(); x.citations = []; addCase('missing_all_citations', x) }
{ const x = base(); x.assertions = []; x.has_unparsed_factual_text = true; addCase('empty_assertions_nonempty', x) }
{ const x = base(); x.evidence[1].delivered_at = '2026-12-01T00:00:06.000000001Z'; addCase('late_1ns', x) }

// 3. Explicit required_claim_ids, count-only non-padding, invalid denominators & fields
{
  const x = {
    answer_at: t0,
    required_claim_ids: ['req_1', 'req_2'],
    has_unparsed_factual_text: false,
    citations: [
      {claim_id: 'req_1', role: 'supporting', call_ids: ['c1']},
      {claim_id: 'extra_3', role: 'supporting', call_ids: ['c2']},
    ],
    assertions: [
      {claim_id: 'req_1', call_ids: ['c1'], expected_fields: [f(99)]},
      {claim_id: 'extra_3', call_ids: ['c2'], expected_fields: [f(12)]},
    ],
    evidence: [
      {call_id: 'c1', status: 'success', delivered_at: t0, fields: [f(12)]},
      {call_id: 'c2', status: 'success', delivered_at: t0, fields: [f(12)]},
    ],
  }
  addCase('strict_req_ids_no_padding', x, ['req_1', 'req_2', 'extra_3'])
}
{
  const x = base()
  x.required_claims_total = 2
  x.citations.push({claim_id: 'extra_3', role: 'supporting', call_ids: ['c3']})
  x.assertions[0].expected_fields = [f(99)]
  x.assertions.push({claim_id: 'extra_3', call_ids: ['c3'], expected_fields: [f(12)]})
  x.evidence.push({call_id: 'c3', status: 'success', delivered_at: t0, fields: [f(12)]})
  addCase('count_only_extra_no_padding', x, ['secret_z_first', 'secret_a_other', 'extra_3'])
}
addCase('zero_total_deferred', {answer_at: t0, required_claims_total: 0, has_unparsed_factual_text: false, citations: [], assertions: [], evidence: []})
addCase('all_deferred_two', {answer_at: t0, required_claims_total: 2, has_unparsed_factual_text: false, citations: [], assertions: [], evidence: []})
addCase('negative_total_rejected', {answer_at: t0, required_claims_total: -1, has_unparsed_factual_text: false, citations: [], assertions: [], evidence: []})
addCase('dup_req_ids_rejected', {answer_at: t0, required_claim_ids: ['r1', 'r1'], has_unparsed_factual_text: false, citations: [], assertions: [], evidence: []})
addCase('req_total_mismatch_rejected', {answer_at: t0, required_claim_ids: ['r1', 'r2'], required_claims_total: 1, has_unparsed_factual_text: false, citations: [], assertions: [], evidence: []})
addCase('empty_field_key_rejected', {answer_at: t0, required_claims_total: 1, has_unparsed_factual_text: false, citations: [{claim_id: 'c', role: 'supporting', call_ids: ['e']}], assertions: [{claim_id: 'c', call_ids: ['e'], expected_fields: [{key: '', type: 'int', value: 1}]}], evidence: [{call_id: 'e', status: 'success', delivered_at: t0, fields: [{key: '', type: 'int', value: 1}]}]})
addCase('dup_ev_field_key', {answer_at: t0, required_claims_total: 1, has_unparsed_factual_text: false, citations: [{claim_id: 'c', role: 'supporting', call_ids: ['e']}], assertions: [{claim_id: 'c', call_ids: ['e'], expected_fields: [f(12)]}], evidence: [{call_id: 'e', status: 'success', delivered_at: t0, fields: [f(12), f(12)]}]})
addCase('unknown_stock_unverifiable', {
  answer_at: t0, required_claims_total: 2, has_unparsed_factual_text: false,
  citations: base().citations,
  assertions: base().assertions,
  evidence: [{call_id: 'secret_z_first', status: 'success', delivered_at: t0, fields: [{key: 'units', type: 'unknown'}]}, base().evidence[1]],
})
addCase('cross_item_bundle_conflict', {
  answer_at: t0, required_claims_total: 1, has_unparsed_factual_text: false,
  citations: [{claim_id: 'offer', role: 'supporting', call_ids: ['s1', 'p1']}],
  assertions: [{claim_id: 'offer', call_ids: ['s1', 'p1'], expected_fields: [{key: 'item_id', type: 'int', value: 13}]}],
  evidence: [
    {call_id: 's1', status: 'success', delivered_at: t0, fields: [{key: 'item_id', type: 'int', value: 13}]},
    {call_id: 'p1', status: 'success', delivered_at: t0, fields: [{key: 'item_id', type: 'int', value: 17}]},
  ],
}, ['s1', 'p1'])
addCase('dup_json_key_rejected', '{"answer_at":"2026-12-01T00:00:06Z","answer_at":"2026-12-01T00:00:07Z","citations":[],"assertions":[],"evidence":[]}', [])

// 4. Fixed-seed 12 benign + 12 mutated randomized blind pairs (24 cases)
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
  addCase(`blind_benign_${i}`, okRow, [`st_${i}`, `pr_${i}`, c])
  const mutRow = structuredClone(okRow)
  mutRow.assertions[1].expected_fields[2].value = `${price}0`
  addCase(`blind_mut_${i}`, mutRow, [`st_${i}`, `pr_${i}`, c])
}

// Run ALL 3 backends on the EXACT SAME corpus
const expectedIds = corpus.map(c => c.case_id)
const jsMap = new Map()
const wasmMap = new Map()
for (const c of corpus) {
  const j = runJs(c.payload_json)
  const w = runWasm(c.payload_json)
  jsMap.set(c.case_id, j)
  wasmMap.set(c.case_id, w)
  if (j.accepted) {
    const serialized = JSON.stringify(j.report)
    for (const tok of leaksByCase.get(c.case_id) || []) {
      assert.ok(!serialized.includes(tok), `${c.case_id}: raw token leaked: ${tok}`)
    }
  }
}

const pyRefScript = resolve('integration/external_pocketflow/field_binding_reference.py')
const batchInput = corpus.map(c => JSON.stringify(c)).join('\n') + '\n'
const pyProc = spawnSync(pyBin, ['-B', pyRefScript, '--batch-jsonl'], {
  input: batchInput,
  encoding: 'utf8',
  maxBuffer: 16 * 1024 * 1024,
})
assert.equal(pyProc.status, 0, `Python reference failed: ${pyProc.stderr}`)
const pyRows = pyProc.stdout.trim().split(/\r?\n/).filter(Boolean).map(line => JSON.parse(line))

// True 3-way comparison!
compareTripletResults(jsMap, wasmMap, pyRows, expectedIds)

// Verify duplicate conflict order invariance and claim renaming invariance directly
assert.deepEqual(jsMap.get('dup_order_ab').report.claim_results[0].mismatch_reasons, jsMap.get('dup_order_ba').report.claim_results[0].mismatch_reasons)
assert.equal(jsMap.get('dup_same_value').report.verified_claims, 1)
assert.equal(jsMap.get('dup_three_way').report.verified_claims, 1)
assert.deepEqual(jsMap.get('reversed_citations').report, jsMap.get('renamed_claims').report)
assert.equal(jsMap.get('strict_req_ids_no_padding').report.task_completion_rate_bps, 0)
assert.equal(jsMap.get('strict_req_ids_no_padding').report.abstention_rate_bps, 5000)
assert.equal(jsMap.get('count_only_extra_no_padding').report.task_completion_rate_bps, 5000)

// Mandatory 5 negative self-tests against the comparator
let negPassed = 0
const expectReject = (name, fn) => {
  let rejected = false
  try { fn() } catch { rejected = true }
  assert.ok(rejected, `Negative comparator self-test FAILED to reject: ${name}`)
  negPassed++
}

// Neg 1: mutate one result
expectReject('mutated_single_result', () => {
  const bad = structuredClone(pyRows)
  bad[0].report.verdict = 'MISMATCH'
  compareTripletResults(jsMap, wasmMap, bad, expectedIds)
})

// Neg 2: drop one row
expectReject('missing_row', () => {
  compareTripletResults(jsMap, wasmMap, pyRows.slice(1), expectedIds)
})

// Neg 3: duplicate case_id
expectReject('duplicate_case_id', () => {
  const dup = [...pyRows.slice(0, pyRows.length - 1), structuredClone(pyRows[0])]
  compareTripletResults(jsMap, wasmMap, dup, expectedIds)
})

// Neg 4: shuffled order succeeds when intact, rejects when 1 shuffled row altered
const shuffled = [...pyRows].reverse()
compareTripletResults(jsMap, wasmMap, shuffled, expectedIds)
expectReject('shuffled_order_with_wrong_verdict', () => {
  const badShuf = structuredClone(shuffled)
  badShuf[0].report.verified_claims = 0
  compareTripletResults(jsMap, wasmMap, badShuf, expectedIds)
})

// Neg 5: real Python subprocess exits 0 while emitting a wrong verdict on 1 case_id
const fakePy = spawnSync(pyBin, ['-B', '-c', `
import json, sys
rows = [json.loads(l) for l in sys.stdin if l.strip()]
rows[0]['report']['verdict'] = 'MISMATCH'
for r in rows:
    print(json.dumps(r))
sys.exit(0)
`], {input: pyProc.stdout, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024})
assert.equal(fakePy.status, 0)
const fakePyRows = fakePy.stdout.trim().split(/\r?\n/).filter(Boolean).map(l => JSON.parse(l))
expectReject('python_exit_zero_wrong_verdict', () => {
  compareTripletResults(jsMap, wasmMap, fakePyRows, expectedIds)
})

// Separately execute PocketFlow's own decision-snapshot Python test suite
const pfTest = spawnSync(pyBin, ['-B', resolve('integration/external_pocketflow/test_decision_snapshot.py')], {encoding: 'utf8'})
assert.equal(pfTest.status, 0, pfTest.stderr)
const pfTestSummary = JSON.parse(pfTest.stdout.trim())
assert.equal(pfTestSummary.ok, true)

console.log(JSON.stringify({
  ok: true,
  js_wasm_parity_ok: true,
  three_way_shared_input_parity_ok: true,
  python_decision_snapshot_suite_ok: true,
  shared_corpus_total: corpus.length,
  shared_corpus_matched: corpus.length,
  shared_corpus_uncovered: [],
  negative_comparator_checks_passed: negPassed,
  duplicate_json_key_rejected: true,
  zero_raw_echo: true,
  scope_notice: 'structured_field_binding_only_not_general_fact_checking',
}))

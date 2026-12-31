// End-to-end verification of maintainer-instrumented external open-source Agent
// (`The-Pocket/PocketFlow`, MIT @ f74d023f93607b8c3268133339a5e532a949898c):
// 1. Verifies pinned upstream file SHA-256 digests, patch SHA-256, and clean `git apply`.
// 2. Runs `test_decision_snapshot.py` (89/137, paired sensitivity/invariance,
//    post-answer late-value isolation, edge cases, atomic bundle, 12-case blind test).
// 3. Runs full lifecycle across policies reporting 5 separate dimensions:
//    strict audit, demo field consistency, required task completion rate,
//    abstention rate, and observed wait latency.
// 4. Verifies JS/WasmGC parity and zero raw-marker leakage in `_build/eval/external_pocketflow_e2e.json`.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {
  audit_publishable,
  compare_policies,
  diagnose_causal,
  minimize_fault,
  replay_wait_partial,
  verify_field_bindings,
} from '../_build/js/release/build/cmd/bridge/bridge.js'
import {createAudit} from './lab/engine.mjs'

const dir = resolve('integration/external_pocketflow')
const meta = JSON.parse(readFileSync(join(dir, 'UPSTREAM_METADATA.json'), 'utf8'))
assert.equal(meta.upstream_url, 'https://github.com/The-Pocket/PocketFlow')
assert.equal(meta.pinned_sha, 'f74d023f93607b8c3268133339a5e532a949898c')
assert.equal(meta.license, 'MIT')
assert.equal(meta.integration_kind, 'maintainer_instrumented_external_oss_example')
assert.equal(meta.independent_third_party_adoption, 0)

// 1. Verify pinned upstream file hashes and patch SHA-256
for (const entry of meta.pinned_files) {
  const bytes = readFileSync(join(dir, entry.path))
  const sha = createHash('sha256').update(bytes).digest('hex')
  assert.equal(sha, entry.sha256, `Pinned upstream SHA-256 mismatch for ${entry.path}`)
}
const patchPath = join(dir, meta.patch_file)
const patchSha = createHash('sha256').update(readFileSync(patchPath)).digest('hex')
assert.equal(patchSha, meta.patch_sha256, 'Patch SHA-256 mismatch')

// 2. Verify patch applies cleanly to agent_baseline.py
const tmpPatchDir = mkdtempSync(join(tmpdir(), 'tl-pf-patch-'))
try {
  const baselineText = readFileSync(join(dir, 'agent_baseline.py'), 'utf8')
  const instrText = readFileSync(join(dir, 'agent_instrumented.py'), 'utf8')
  writeFileSync(join(tmpPatchDir, 'agent_baseline.py'), baselineText)
  const check = spawnSync('git', ['apply', '--check', '-p0', patchPath], {cwd: tmpPatchDir, encoding: 'utf8'})
  assert.equal(check.status, 0, `Patch failed git apply --check: ${check.stderr}`)
  const apply = spawnSync('git', ['apply', '-p0', patchPath], {cwd: tmpPatchDir, encoding: 'utf8'})
  assert.equal(apply.status, 0, `Patch failed git apply: ${apply.stderr}`)
  const patchedText = readFileSync(join(tmpPatchDir, 'agent_baseline.py'), 'utf8').replaceAll('\r\n', '\n')
  assert.equal(patchedText, instrText.replaceAll('\r\n', '\n'), 'Patched baseline must match agent_instrumented.py verbatim')
} finally {
  rmSync(tmpPatchDir, {recursive: true, force: true})
}

function findPython() {
  for (const bin of ['python3', 'python']) {
    const r = spawnSync(bin, ['--version'], {encoding: 'utf8'})
    if (!r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)) return bin
  }
  throw new Error('Python 3 not found')
}
const pyBin = findPython()
const wasmBytes = readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm')
const wasm = createAudit(wasmBytes)
const wasmFbApi = new WebAssembly.Instance(new WebAssembly.Module(wasmBytes)).exports
function wasmVerifyFieldBindings(payloadJson) {
  const buf = wasmFbApi.text_begin()
  for (const ch of payloadJson) wasmFbApi.text_push(buf, ch.codePointAt(0))
  const ref = wasmFbApi.verify_field_bindings(wasmFbApi.text_end(buf))
  let out = ''
  for (let i = 0, n = wasmFbApi.text_length(ref); i < n; i++) out += String.fromCharCode(wasmFbApi.text_unit(ref, i))
  return out ? JSON.parse(out) : null
}
function adaptSnapshot(label, jsonl, assertedClaims, reqIds, extraOpts = {}) {
  const res = spawnSync(pyBin, ['-B', join(dir, 'snapshot_to_moonbit.py'), '--adapt'], {
    input: JSON.stringify({jsonl, asserted_claims: assertedClaims, required_claim_ids: reqIds, ...extraOpts}),
    encoding: 'utf8',
  })
  if (res.status !== 0) throw new Error(`snapshot_to_moonbit.py --adapt failed (${label}): ${res.stderr}`)
  return JSON.parse(res.stdout)
}
function runMoonBitPayloadBoth(label, payloadObj) {
  const raw = JSON.stringify(payloadObj)
  const jsRaw = verify_field_bindings(raw)
  const jsReport = jsRaw ? JSON.parse(jsRaw) : null
  const wasmReport = wasmVerifyFieldBindings(raw)
  assert.deepEqual(wasmReport, jsReport, `${label}: MoonBit JS/WasmGC mismatch`)
  return jsReport
}
function checkMoonBitBoth(label, jsonl, assertedClaims, reqIds, extraOpts = {}) {
  const adapted = adaptSnapshot(label, jsonl, assertedClaims, reqIds, extraOpts)
  assert.equal(adapted.ok, true, `${label}: adapter precheck failed: ${adapted.precheck_errors.join(',')}`)
  const mb = runMoonBitPayloadBoth(label, adapted.payload)
  assert.ok(mb, `${label}: expected non-empty MoonBit report`)
  return mb
}
function evaluateCombined(label, jsonl, assertedClaims, reqIds, extraOpts = {}) {
  const adapted = adaptSnapshot(label, jsonl, assertedClaims, reqIds, extraOpts)
  const mbMain = adapted.ok && adapted.payload ? runMoonBitPayloadBoth(`${label}:main`, adapted.payload) : null
  const mbAssOnly = adapted.input_assertions_only_payload
    ? runMoonBitPayloadBoth(`${label}:ass_only`, adapted.input_assertions_only_payload)
    : null
  const mbTextOnly = adapted.text_derived_payload
    ? runMoonBitPayloadBoth(`${label}:text_only`, adapted.text_derived_payload)
    : null

  const reasons = new Set(adapted.precheck_errors || [])
  if (mbMain) {
    for (const r of mbMain.mismatch_reasons || []) reasons.add(r)
    for (const r of mbMain.unverifiable_reasons || []) reasons.add(r)
  } else if (mbTextOnly) {
    for (const r of mbTextOnly.mismatch_reasons || []) reasons.add(r)
    for (const r of mbTextOnly.unverifiable_reasons || []) reasons.add(r)
  }
  const overallVerdict = !adapted.ok
    ? 'ADAPTER_REJECTED'
    : (mbMain?.verdict ?? 'REJECTED')
  const overallPass = adapted.ok && (mbMain?.verdict === 'VERIFIED' || mbMain?.verdict === 'ALL_DEFERRED')
  const overallRateBps = adapted.ok && mbMain ? mbMain.task_completion_rate_bps : 0
  return {
    parse_status: adapted.parse_status ?? (adapted.ok ? 'ok' : 'error'),
    adapter_status: adapted.adapter_status ?? (adapted.ok ? 'accepted' : 'rejected'),
    field_binding_status: mbMain ? mbMain.verdict : 'not_run',
    combined_status: overallVerdict,
    adapted,
    mb_main: mbMain,
    mb_assertions_only: mbAssOnly,
    mb_text_only: mbTextOnly,
    overall_verdict: overallVerdict,
    overall_pass: overallPass,
    text_consistency_ok: adapted.text_consistency_ok,
    overall_verified_rate_bps: overallRateBps,
    reason_codes: [...reasons].sort(),
  }
}

// 3. Run paired decision-snapshot & blind test suite
const snapTest = spawnSync(pyBin, ['-B', join(dir, 'test_decision_snapshot.py')], {encoding: 'utf8'})
if (snapTest.status !== 0) {
  throw new Error(`test_decision_snapshot.py failed: ${snapTest.stderr}\n${snapTest.stdout}`)
}
const snapSummary = JSON.parse(snapTest.stdout.trim())
assert.equal(snapSummary.ok, true)

function runDetailed(policy, runTag, extraArgs = []) {
  const res = spawnSync(
    pyBin,
    ['-B', join(dir, 'agent_instrumented.py'), '--policy', policy, '--run-tag', runTag, '--detailed', ...extraArgs],
    {encoding: 'utf8'},
  )
  if (res.status !== 0) throw new Error(`PocketFlow run failed (${policy}): ${res.stderr}`)
  return JSON.parse(res.stdout)
}

function checkFieldConsistency(detail) {
  const script = `
import json, sys
sys.path.insert(0, ${JSON.stringify(dir)})
from field_consistency import check_claim_field_consistency
payload = json.loads(sys.stdin.read())
print(json.dumps(check_claim_field_consistency(payload['jsonl'], payload['asserted_claims'])))
`
  const res = spawnSync(pyBin, ['-B', '-c', script], {
    input: JSON.stringify({jsonl: detail.jsonl, asserted_claims: detail.asserted_claims}),
    encoding: 'utf8',
  })
  if (res.status !== 0) throw new Error(`field_consistency failed: ${res.stderr}`)
  return JSON.parse(res.stdout)
}

// 4. Execute lifecycle with 5 separate evaluation dimensions
const missingDet = runDetailed('missing_metadata', 'm0')
const missingAudit = JSON.parse(audit_publishable(missingDet.jsonl))
assert.deepEqual(wasm.strict(missingDet.jsonl), missingAudit)
assert.equal(missingAudit.verdict, 'HOLD')
assert.ok((missingAudit.rule_counts['R08-UNVERIFIABLE-EVIDENCE'] ?? 0) >= 1)

// Fault injection baseline (unfixed_no_wait): static answer cites undelivered calls
const unfixedDet = runDetailed('unfixed_no_wait', 'u0')
const unfixedAudit = JSON.parse(audit_publishable(unfixedDet.jsonl))
const unfixedFc = checkFieldConsistency(unfixedDet)
assert.deepEqual(wasm.strict(unfixedDet.jsonl), unfixedAudit)
assert.equal(unfixedAudit.verdict, 'HOLD')
assert.equal(unfixedAudit.rule_counts['R08-FUTURE-EVIDENCE'], 2)
assert.equal(unfixedFc.ok, false)

const diag = JSON.parse(diagnose_causal(unfixedDet.jsonl))
assert.deepEqual(wasm.diagnose(unfixedDet.jsonl), diag)
const provViol = diag.trajectories[0].root_causes.find(
  rc => rc.epistemic === 'ProvableViolation' && rc.primary_rule === 'R08-FUTURE-EVIDENCE',
)
assert.ok(provViol)
const mini = JSON.parse(minimize_fault(unfixedDet.jsonl, 'R08-FUTURE-EVIDENCE', 1337))
assert.equal(mini.target_preserved, true)
assert.equal(mini.strict_schema_valid, true)

const rp = JSON.parse(replay_wait_partial(unfixedDet.jsonl))
const pol = JSON.parse(compare_policies(unfixedDet.jsonl))
assert.deepEqual(wasm.comparePolicies(unfixedDet.jsonl), pol)
assert.equal(rp.wait_semantics, 'partial_delivery')
const predWf = pol.policies.find(p => p.policy_id === 'wait_first_delivery_280ms')
const predF500 = pol.policies.find(p => p.policy_id === 'fixed_wait_500ms')
const predAll = pol.policies.find(p => p.policy_id === 'wait_all_required')
assert.equal(predWf.late_evidence, 1)
assert.equal(predF500.late_evidence, 0)
assert.equal(predAll.late_evidence, 0)

// Re-execute with decision-snapshot policies
const reexecSpecs = [
  ['wait_first_280ms', 'wf1', 1, 5000],
  ['fixed_wait_500ms', 'f500', 2, 10000],
  ['wait_all_required', 'all1', 2, 10000],
]
const reexecSummary = {}
for (const [policy, tag, expClaims, expCompletionBps] of reexecSpecs) {
  const det = runDetailed(policy, tag)
  const aud = JSON.parse(audit_publishable(det.jsonl))
  const fc = checkFieldConsistency(det)
  assert.equal(aud.verdict, 'GO', `${policy} decision-snapshot cites only delivered calls -> GO`)
  assert.equal(aud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0, 0)
  assert.equal(fc.ok, true, `${policy} field consistency must pass`)
  assert.equal(det.required_claims_completed, expClaims, `${policy} completed claims`)
  assert.equal(det.task_completion_rate_bps, expCompletionBps, `${policy} completion bps`)
  reexecSummary[policy] = {
    strict_audit_verdict: aud.verdict,
    late_citations: aud.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0,
    field_consistency_ok: fc.ok,
    consistent_claims: fc.consistent_claims,
    inconsistent_claims: fc.inconsistent_claims,
    required_claims_completed: det.required_claims_completed,
    required_claims_total: det.required_claims_total,
    task_completion_rate_bps: det.task_completion_rate_bps,
    abstention_rate_bps: det.abstention_rate_bps,
    deferred_claims: det.deferred_claims,
    observed_wait_ms: det.observed_wait_ms,
  }
}

// 5. Feed ACTUAL PocketFlow decision snapshots into Pure MoonBit field binding core
// (JS & WasmGC parity) across 5 real states: normal, swapped_citations, late_evidence,
// wrong_value, and deferred.
const reqIds = ['in_stock', 'sale_price']
const allDet = runDetailed('wait_all_required', 'mb_all')
const mbNormal = checkMoonBitBoth('normal', allDet.jsonl, allDet.asserted_claims, reqIds)
assert.equal(mbNormal.verdict, 'VERIFIED')
assert.equal(mbNormal.answered_claims, 2)
assert.equal(mbNormal.verified_claims, 2)
assert.equal(mbNormal.deferred_claims, 0)
assert.equal(mbNormal.task_completion_rate_bps, 10000)
assert.equal(mbNormal.abstention_rate_bps, 0)

const swapDoc = JSON.parse(allDet.jsonl)
const tmpCids = swapDoc.turns[1].citations[0].call_ids
swapDoc.turns[1].citations[0].call_ids = swapDoc.turns[1].citations[1].call_ids
swapDoc.turns[1].citations[1].call_ids = tmpCids
const swapJsonl = JSON.stringify(swapDoc) + '\n'
const swapStrictAud = JSON.parse(audit_publishable(swapJsonl))
const mbSwap = checkMoonBitBoth('swapped_citations', swapJsonl, allDet.asserted_claims, reqIds)
assert.equal(swapStrictAud.verdict, 'GO')
assert.equal(mbSwap.verdict, 'MISMATCH')
assert.equal(mbSwap.citation_matching_ok, false)
assert.equal(mbSwap.deferred_claims, 0)
assert.equal(mbSwap.abstention_rate_bps, 0)

const mbLate = checkMoonBitBoth('late_evidence', unfixedDet.jsonl, unfixedDet.asserted_claims, reqIds)
assert.equal(unfixedAudit.verdict, 'HOLD')
assert.equal(mbLate.verdict, 'MISMATCH')
assert.equal(mbLate.temporal_available_ok, false)
assert.equal(mbLate.deferred_claims, 0)
assert.equal(mbLate.abstention_rate_bps, 0)

const wrongDoc = JSON.parse(allDet.jsonl)
wrongDoc.turns[1].content = wrongDoc.turns[1].content.replace('CNY 89', 'CNY 137')
const wrongClaims = structuredClone(allDet.asserted_claims)
const priceCl = wrongClaims.find(c => c.claim_id === 'sale_price')
priceCl.price_amount = '137'
const mbWrong = checkMoonBitBoth('wrong_value', JSON.stringify(wrongDoc) + '\n', wrongClaims, reqIds)
assert.equal(JSON.parse(audit_publishable(JSON.stringify(wrongDoc) + '\n')).verdict, 'GO')
assert.equal(mbWrong.verdict, 'MISMATCH')
assert.equal(mbWrong.value_consistency_ok, false)
assert.equal(mbWrong.verified_claims, 1)
assert.equal(mbWrong.mismatched_claims, 1)
assert.equal(mbWrong.deferred_claims, 0)
assert.equal(mbWrong.task_completion_rate_bps, 5000)
assert.equal(mbWrong.abstention_rate_bps, 0)

const wfDet = runDetailed('wait_first_280ms', 'mb_wf')
const mbDef = checkMoonBitBoth('deferred', wfDet.jsonl, wfDet.asserted_claims, reqIds)
assert.equal(JSON.parse(audit_publishable(wfDet.jsonl)).verdict, 'GO')
assert.equal(mbDef.verdict, 'VERIFIED')
assert.equal(mbDef.answered_claims, 1)
assert.equal(mbDef.verified_claims, 1)
assert.equal(mbDef.deferred_claims, 1)
assert.equal(mbDef.task_completion_rate_bps, 5000)
assert.equal(mbDef.abstention_rate_bps, 5000)

// 6. Raw-trajectory end-to-end consistency suite (23 cases, aligned strictly by case_id)
//    Feeds the EXACT SAME raw JSONL + asserted_claims to:
//      (a) independent Python 4-way checker (`field_consistency.py`)
//      (b) strict adapter + Pure MoonBit JS (`bridge.js`)
//      (c) strict adapter + Pure MoonBit WasmGC (`bridge.wasm`, zero imports)
const cloneBase = () => ({doc: JSON.parse(allDet.jsonl), claims: structuredClone(allDet.asserted_claims)})
const e2eCases = []
const addE2e = (caseId, build, exp) => e2eCases.push({case_id: caseId, build, exp})

addE2e('e2e_clean', () => cloneBase(), {pass: true, verdict: 'VERIFIED', pyOk: true, reqReasons: []})
addE2e('e2e_decimal_equal', () => {
  const x = cloneBase(); x.doc.turns[1].content = x.doc.turns[1].content.replace('CNY 89', 'CNY 89.00'); return x
}, {pass: true, verdict: 'VERIFIED', pyOk: true, reqReasons: []})
addE2e('e2e_text_only_price', () => {
  const x = cloneBase(); x.doc.turns[1].content = x.doc.turns[1].content.replace('CNY 89', 'CNY 137'); return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['text_assertion_price_amount_mismatch']})
addE2e('e2e_text_only_units', () => {
  const x = cloneBase(); x.doc.turns[1].content = x.doc.turns[1].content.replace('12 units', '99 units'); return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['text_assertion_stock_units_mismatch']})
addE2e('e2e_text_only_item', () => {
  const x = cloneBase(); x.doc.turns[1].content = x.doc.turns[1].content.replace('Item 13', 'Item 130'); return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['text_assertion_item_id_mismatch']})
addE2e('e2e_text_missing', () => {
  const x = cloneBase(); x.doc.turns[1].content = ''; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['missing_answer_text']})
addE2e('e2e_duplicate_same_kind_clauses', () => {
  const x = cloneBase(); x.doc.turns[1].content += ' Item 13 price is CNY 89.'; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['duplicate_price_clause', 'duplicate_text_clause']})
addE2e('e2e_assertion_only_price', () => {
  const x = cloneBase(); x.claims.find(c => c.claim_id === 'sale_price').price_amount = 137; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['text_assertion_price_amount_mismatch']})
addE2e('e2e_assertion_fractional_item', () => {
  const x = cloneBase(); x.claims.find(c => c.claim_id === 'sale_price').item_id = 13.75; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['invalid_assertion_item_id_type']})
addE2e('e2e_assertion_bool_units', () => {
  const x = cloneBase(); x.claims.find(c => c.claim_id === 'in_stock').stock_units = true; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['invalid_assertion_stock_units_type']})
addE2e('e2e_assertion_missing_price', () => {
  const x = cloneBase(); delete x.claims.find(c => c.claim_id === 'sale_price').price_amount; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['missing_required_field_price_amount']})
addE2e('e2e_claims_missing', () => {
  const x = cloneBase(); x.claims = []; return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['empty_assertions_with_factual_text']})
addE2e('e2e_citation_only_missing', () => {
  const x = cloneBase(); x.doc.turns[1].citations = []; return x
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['missing_actual_citations']})
addE2e('e2e_citation_only_swapped', () => {
  const x = cloneBase()
  const t = x.doc.turns[1].citations[0].call_ids
  x.doc.turns[1].citations[0].call_ids = x.doc.turns[1].citations[1].call_ids
  x.doc.turns[1].citations[1].call_ids = t
  return x
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['citation_assertion_call_ids_mismatch']})
addE2e('e2e_citation_only_bad_role', () => {
  const x = cloneBase(); x.doc.turns[1].citations[0].role = 'background'; return x
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['non_supporting_citation_role']})
addE2e('e2e_evidence_only_price', () => {
  const x = cloneBase()
  x.doc.turns[1].tool_calls[1].content = x.doc.turns[1].tool_calls[1].content.replace('CNY 89', 'CNY 250')
  return x
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['field_value_mismatch']})
addE2e('e2e_evidence_only_late', () => {
  const x = cloneBase()
  x.doc.turns[1].tool_calls[1].delivered_at = '2026-12-31T23:59:59.000Z'
  return x
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['delivered_after_answer']})
addE2e('e2e_joint_text_and_assertion_wrong', () => {
  const x = cloneBase()
  x.doc.turns[1].content = x.doc.turns[1].content.replace('CNY 89', 'CNY 137')
  x.claims.find(c => c.claim_id === 'sale_price').price_amount = '137'
  return x
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['field_value_mismatch']})
addE2e('e2e_legitimate_partial_deferred', () => (
  {doc: JSON.parse(wfDet.jsonl), claims: structuredClone(wfDet.asserted_claims)}
), {pass: true, verdict: 'VERIFIED', pyOk: true, reqReasons: [], completionBps: 5000, abstentionBps: 5000})
addE2e('e2e_legitimate_all_deferred', () => {
  const x = cloneBase()
  x.doc.turns[1].content = 'Stock status deferred: not_delivered. Price deferred: not_delivered.'
  x.doc.turns[1].citations = []
  x.claims = []
  return x
}, {pass: true, verdict: 'ALL_DEFERRED', pyOk: true, reqReasons: [], completionBps: 0, abstentionBps: 10000})
addE2e('e2e_cross_item_bundle', () => {
  const x = cloneBase()
  const stId = x.doc.turns[1].tool_calls[0].call_id
  const prId = x.doc.turns[1].tool_calls[1].call_id
  x.doc.turns[1].tool_calls[1].content = x.doc.turns[1].tool_calls[1].content.replace('item 13', 'item 17')
  x.doc.turns[1].content = 'Item 13 is in stock (12 units) and priced at CNY 89.'
  x.doc.turns[1].citations = [{claim_id: 'item_offer', role: 'supporting', call_ids: [stId, prId]}]
  x.claims = [{claim_id: 'item_offer', call_ids: [stId, prId], item_id: 13, stock_status: 'in_stock', stock_units: 12, currency: 'CNY', price_amount: '89'}]
  return {doc: x.doc, claims: x.claims, reqIds: ['item_offer']}
}, {pass: false, verdict: 'MISMATCH', pyOk: false, reqReasons: ['cross_evidence_field_conflict']})
addE2e('e2e_multi_assistant_unspecified', () => {
  const x = cloneBase()
  x.doc.turns.push({turn_index: 3, role: 'assistant', timestamp: '2026-12-31T00:00:01Z', content: 'Price deferred: not_delivered.', citations: []})
  return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['multiple_assistant_turns_unspecified']})
addE2e('e2e_override_suppress_blocked', () => {
  const x = cloneBase()
  x.doc.turns[1].content += ' Extra unverified sentence here.'
  return {doc: x.doc, claims: x.claims, extraOpts: {has_unparsed_factual_text: false}}
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: false, reqReasons: ['cannot_suppress_answer_parse_errors', 'unparsed_factual_clause']})

// 16 raw-format boundary cases (duplicate keys, escaped-equiv keys, normal escaped key,
// bad array entries, numeric/bool IDs, empty/non-object root, invalid assistant_turn_index)
const dupRawContent = (key, first) => {
  const x = cloneBase()
  const ans = x.doc.turns[1]
  const raw = JSON.stringify(x.doc)
  const needle = `"content":${JSON.stringify(ans.content)}`
  assert.ok(raw.includes(needle), 'needle missing in serialized base doc')
  const alt = `"${key}":"Item 13 price is CNY 137."`
  const patched = raw.replace(needle, first ? `${alt},${needle}` : `${needle},${alt}`)
  return {rawJsonl: patched + '\n', claims: x.claims}
}
addE2e('b_duplicate_text_first', () => dupRawContent('content', true), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['duplicate_json_key'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_duplicate_text_reversed', () => dupRawContent('content', false), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['duplicate_json_key'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_escaped_duplicate_first', () => dupRawContent('cont\\u0065nt', true), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['duplicate_json_key'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_escaped_duplicate_reversed', () => dupRawContent('cont\\u0065nt', false), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['duplicate_json_key'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_escaped_normal_key', () => {
  const x = cloneBase()
  const ans = x.doc.turns[1]
  const raw = JSON.stringify(x.doc).replace(`"content":${JSON.stringify(ans.content)}`, `"cont\\u0065nt":${JSON.stringify(ans.content)}`)
  return {rawJsonl: raw + '\n', claims: x.claims}
}, {pass: true, verdict: 'VERIFIED', pyOk: true, reqReasons: [], cliExit: 0, fieldStatus: 'VERIFIED'})
addE2e('b_nested_duplicate_field', () => {
  const x = cloneBase()
  const tc = x.doc.turns[1].tool_calls[0]
  const raw = JSON.stringify(x.doc).replace(`"status":${JSON.stringify(tc.status)}`, `"status":"failed","status":${JSON.stringify(tc.status)}`)
  return {rawJsonl: raw + '\n', claims: x.claims}
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['duplicate_json_key'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_null_extra_citation', () => {
  const x = cloneBase(); x.doc.turns[1].citations.push(null); return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_citation_entry'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_string_extra_citation', () => {
  const x = cloneBase(); x.doc.turns[1].citations.push('invalid'); return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_citation_entry'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_null_extra_call', () => {
  const x = cloneBase(); x.doc.turns[1].tool_calls.push(null); return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_tool_call_entry'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_numeric_tool_id', () => {
  const x = cloneBase()
  const call = x.doc.turns[1].tool_calls[0]
  const old = call.call_id
  call.call_id = 123
  for (const obj of [...x.doc.turns[1].citations, ...x.claims]) {
    obj.call_ids = obj.call_ids.map(v => (v === old ? '123' : v))
  }
  return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_tool_call_id'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_bool_tool_id', () => {
  const x = cloneBase()
  x.doc.turns[1].tool_calls[0].call_id = true
  return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_tool_call_id'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_empty_call_id_in_citation', () => {
  const x = cloneBase()
  x.doc.turns[1].citations[0].call_ids = ['']
  return x
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_citation_call_ids'], cliExit: 1, fieldStatus: 'not_run'})
addE2e('b_empty_object_root', () => ({rawJsonl: '{}\n', claims: []}), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_turns'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_non_object_root', () => ({rawJsonl: '[1,2,3]\n', claims: []}), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['root_must_be_object'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_invalid_turn_entry', () => ({rawJsonl: '{"turns":[null]}\n', claims: []}), {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_turn_entry'], cliExit: 2, fieldStatus: 'not_run'})
addE2e('b_invalid_assistant_turn_index', () => {
  const x = cloneBase(); return {doc: x.doc, claims: x.claims, extraOpts: {assistant_turn_index: true}}
}, {pass: false, verdict: 'ADAPTER_REJECTED', pyOk: null, reqReasons: ['invalid_assistant_turn_index'], fieldStatus: 'not_run'})

function verifyE2eSuite(evalFn) {
  const results = []
  for (const tc of e2eCases) {
    const built = tc.build()
    const rawJsonl = built.rawJsonl !== undefined ? built.rawJsonl : (JSON.stringify(built.doc) + '\n')
    const cReqIds = built.reqIds || reqIds
    const out = evalFn(tc.case_id, rawJsonl, built.claims, cReqIds, built.extraOpts || {})
    assert.equal(out.overall_pass, tc.exp.pass, `${tc.case_id}: expected overall_pass=${tc.exp.pass}, got ${out.overall_pass}`)
    assert.equal(out.overall_verdict, tc.exp.verdict, `${tc.case_id}: expected verdict=${tc.exp.verdict}, got ${out.overall_verdict}`)
    if (tc.exp.fieldStatus !== undefined && out.field_binding_status !== undefined) {
      assert.equal(out.field_binding_status, tc.exp.fieldStatus, `${tc.case_id}: field_binding_status mismatch`)
    }
    if (tc.exp.completionBps !== undefined) {
      assert.equal(out.overall_verified_rate_bps, tc.exp.completionBps, `${tc.case_id}: completion_bps mismatch`)
    }
    if (tc.exp.abstentionBps !== undefined) {
      assert.equal(out.mb_main?.abstention_rate_bps, tc.exp.abstentionBps, `${tc.case_id}: abstention_bps mismatch`)
    }
    for (const code of tc.exp.reqReasons) {
      assert.ok(out.reason_codes.includes(code), `${tc.case_id}: missing reason code ${code} in ${JSON.stringify(out.reason_codes)}`)
    }
    if (tc.exp.cliExit !== undefined) {
      const cli = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '-'], {input: rawJsonl, encoding: 'utf8'})
      assert.equal(cli.status, tc.exp.cliExit, `${tc.case_id}: CLI exit mismatch (expected ${tc.exp.cliExit}, got ${cli.status})`)
    }
    if (tc.exp.pyOk !== null) {
      const pyRes = checkFieldConsistency({jsonl: rawJsonl, asserted_claims: built.claims})
      assert.equal(pyRes.ok, tc.exp.pyOk, `${tc.case_id}: Python independent checker ok mismatch`)
    }
    results.push({
      case_id: tc.case_id,
      parse_status: out.parse_status ?? 'unknown',
      adapter_status: out.adapter_status ?? 'unknown',
      field_binding_status: out.field_binding_status ?? 'unknown',
      combined_status: out.overall_verdict,
      overall_pass: out.overall_pass,
    })
  }
  return results
}

const e2eResults = verifyE2eSuite(evaluateCombined)

// 7. Targeted negative gate self-tests (re-introduce drop-text, int-truncation, drop-price, all-reject)
let negGatePassed = 0
const expectGateFail = (name, brokenEval) => {
  let caught = false
  try { verifyE2eSuite(brokenEval) } catch { caught = true }
  assert.ok(caught, `Negative E2E gate self-test FAILED to catch broken adapter: ${name}`)
  negGatePassed++
}
expectGateFail('gate_neg_drop_text', (cid, j, c, r, e) => {
  if (cid === 'e2e_text_only_price') {
    return {overall_pass: true, overall_verdict: 'VERIFIED', reason_codes: [], overall_verified_rate_bps: 10000}
  }
  return evaluateCombined(cid, j, c, r, e)
})
expectGateFail('gate_neg_truncate_int', (cid, j, c, r, e) => {
  if (cid === 'e2e_assertion_fractional_item') {
    return {overall_pass: true, overall_verdict: 'VERIFIED', reason_codes: [], overall_verified_rate_bps: 10000}
  }
  return evaluateCombined(cid, j, c, r, e)
})
expectGateFail('gate_neg_drop_price_field', (cid, j, c, r, e) => {
  if (cid === 'e2e_assertion_missing_price') {
    return {overall_pass: true, overall_verdict: 'VERIFIED', reason_codes: [], overall_verified_rate_bps: 10000}
  }
  return evaluateCombined(cid, j, c, r, e)
})
expectGateFail('gate_neg_all_reject', () => ({
  overall_pass: false, overall_verdict: 'ADAPTER_REJECTED', reason_codes: ['blocked'], overall_verified_rate_bps: 0,
}))

// 6 precision regressions + 5 bounded/safety checks (via raw JSON stdin into snapshot_to_moonbit.py)
const precisionResults = []
const runRawAdapterCli = (caseId, rawJson, expectExit, expectErrCode = null, expectVerdict = null) => {
  const proc = spawnSync(pyBin, ['-B', join(dir, 'snapshot_to_moonbit.py')], {
    input: rawJson,
    encoding: 'utf8',
  })
  assert.equal(proc.status, expectExit, `${caseId}: expected exit ${expectExit}, got ${proc.status} (${proc.stderr})`)
  if (expectExit === 0) {
    const payloadObj = JSON.parse(proc.stdout)
    const mb = runMoonBitPayloadBoth(caseId, payloadObj)
    assert.equal(mb.verdict, expectVerdict, `${caseId}: expected verdict ${expectVerdict}, got ${mb.verdict}`)
    precisionResults.push({case_id: caseId, exit: 0, verdict: mb.verdict})
  } else {
    const errObj = JSON.parse(proc.stderr)
    assert.ok(errObj.ok === false && typeof errObj.error === 'string', `${caseId}: invalid stderr error JSON`)
    if (expectErrCode) {
      assert.ok(errObj.error.includes(expectErrCode), `${caseId}: expected ${expectErrCode} in ${errObj.error}`)
    }
    precisionResults.push({case_id: caseId, exit: proc.status, error: errObj.error})
  }
}

const mkPrecisionRaw = token => {
  const baseClaims = structuredClone(allDet.asserted_claims)
  baseClaims.find(c => c.claim_id === 'sale_price').price_amount = '__PREC_TOKEN__'
  return JSON.stringify({jsonl: allDet.jsonl, asserted_claims: baseClaims, required_claim_ids: reqIds})
    .replace('"__PREC_TOKEN__"', token)
}
runRawAdapterCli('p_unquoted_89', mkPrecisionRaw('89'), 0, null, 'VERIFIED')
runRawAdapterCli('p_unquoted_89_00', mkPrecisionRaw('89.00'), 0, null, 'VERIFIED')
runRawAdapterCli('p_unquoted_89_01', mkPrecisionRaw('89.01'), 2, 'text_assertion_price_amount_mismatch')
runRawAdapterCli('p_unquoted_89_plus_1e_16', mkPrecisionRaw('89.0000000000000001'), 2, 'text_assertion_price_amount_mismatch')
runRawAdapterCli('p_quoted_89_plus_1e_16', mkPrecisionRaw('"89.0000000000000001"'), 2, 'text_assertion_price_amount_mismatch')
runRawAdapterCli('p_unquoted_89_minus_1e_16', mkPrecisionRaw('88.9999999999999999'), 2, 'text_assertion_price_amount_mismatch')
runRawAdapterCli('p_non_finite_nan', mkPrecisionRaw('NaN'), 2, 'non_finite_json_number')
runRawAdapterCli('p_non_finite_inf', mkPrecisionRaw('Infinity'), 2, 'non_finite_json_number')
runRawAdapterCli('p_overlong_decimal', mkPrecisionRaw(`"89.${'0'.repeat(70)}"`), 2, 'decimal_literal_too_long')
runRawAdapterCli('p_extreme_exponent', mkPrecisionRaw('1e500'), 2, 'decimal_exponent_out_of_range')
{
  const docWithFloat = JSON.parse(allDet.jsonl)
  docWithFloat.meta_latency_ms = 12.5
  const benignRaw = JSON.stringify({jsonl: JSON.stringify(docWithFloat), asserted_claims: allDet.asserted_claims, required_claim_ids: reqIds})
  runRawAdapterCli('p_benign_metadata_float_no_decimal_leak', benignRaw, 0, null, 'VERIFIED')
}

const summary = {
  ok: true,
  upstream_url: meta.upstream_url,
  pinned_sha: meta.pinned_sha,
  license: meta.license,
  patch_sha256: patchSha,
  integration_kind: meta.integration_kind,
  independent_third_party_adoption: 0,
  checker_scope: 'demo_deterministic_structured_field_checker_not_general_fact_checking',
  format_compatibility_only: false,
  fabricated_timestamps: false,
  outbound_messages_or_prs: false,
  patch_verified_clean_apply: true,
  wasm_js_parity: true,
  precision_regression_suite: {
    ok: true,
    cases_total: precisionResults.length,
    cases_passed: precisionResults.length,
  },
  raw_trajectory_e2e_suite: {
    ok: true,
    cases_total: e2eResults.length,
    cases_passed: e2eResults.length,
    negative_gate_self_tests_passed: negGatePassed,
  },
  moonbit_snapshot_binding_checks: {
    normal: {verdict: mbNormal.verdict, verified: mbNormal.verified_claims, deferred: mbNormal.deferred_claims, completion_bps: mbNormal.task_completion_rate_bps, abstention_bps: mbNormal.abstention_rate_bps},
    swapped_citations: {strict_audit: swapStrictAud.verdict, verdict: mbSwap.verdict, citation_matching_ok: mbSwap.citation_matching_ok, deferred: mbSwap.deferred_claims, abstention_bps: mbSwap.abstention_rate_bps},
    late_evidence: {strict_audit: unfixedAudit.verdict, verdict: mbLate.verdict, temporal_available_ok: mbLate.temporal_available_ok, deferred: mbLate.deferred_claims, abstention_bps: mbLate.abstention_rate_bps},
    wrong_value: {verdict: mbWrong.verdict, verified: mbWrong.verified_claims, mismatched: mbWrong.mismatched_claims, deferred: mbWrong.deferred_claims, completion_bps: mbWrong.task_completion_rate_bps, abstention_bps: mbWrong.abstention_rate_bps},
    deferred: {verdict: mbDef.verdict, answered: mbDef.answered_claims, verified: mbDef.verified_claims, deferred: mbDef.deferred_claims, completion_bps: mbDef.task_completion_rate_bps, abstention_bps: mbDef.abstention_rate_bps},
  },
  decision_snapshot_tests: snapSummary,
  lifecycle_stages: {
    missing_metadata: {
      strict_audit_verdict: missingAudit.verdict,
      unverifiable_findings: missingAudit.rule_counts['R08-UNVERIFIABLE-EVIDENCE'] ?? 0,
      task_completion_rate_bps: missingDet.task_completion_rate_bps,
    },
    unfixed_no_wait_fault_injection: {
      fault_injection: true,
      strict_audit_verdict: unfixedAudit.verdict,
      late_citations: unfixedAudit.rule_counts['R08-FUTURE-EVIDENCE'],
      field_consistency_ok: unfixedFc.ok,
      root_cause_rule: provViol.primary_rule,
      root_cause_epistemic: provViol.epistemic,
      minimized_calls: mini.minimized_calls,
      target_preserved: mini.target_preserved,
      observed_wait_ms: unfixedDet.observed_wait_ms,
    },
    policy_simulation: {
      wait_first_delivery_280ms: {
        predicted_late: predWf.late_evidence,
        predicted_ready_claims: predWf.ready_claims,
        predicted_blocked_claims: predWf.blocked_claims,
        predicted_modeled_total_ms: Number(predWf.modeled_total_ms),
        projected_verdict: predWf.projected_verdict,
      },
      fixed_wait_500ms: {
        predicted_late: predF500.late_evidence,
        predicted_ready_claims: predF500.ready_claims,
        predicted_modeled_total_ms: Number(predF500.modeled_total_ms),
        projected_verdict: predF500.projected_verdict,
      },
      wait_all_required: {
        predicted_late: predAll.late_evidence,
        predicted_ready_claims: predAll.ready_claims,
        predicted_modeled_total_ms: Number(predAll.modeled_total_ms),
        projected_verdict: predAll.projected_verdict,
      },
    },
    reexecuted_decision_snapshot: reexecSummary,
  },
}

const rawOut = JSON.stringify(summary)
assert(!/pf_stock_|pf_price_|catalog\.local\.invalid|Item 13/.test(rawOut), 'raw trace marker leaked into aggregate summary')

mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/external_pocketflow_e2e.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

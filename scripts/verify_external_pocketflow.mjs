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
const wasm = createAudit(readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm'))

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

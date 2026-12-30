// End-to-end verification of maintainer-instrumented external open-source Agent
// (`The-Pocket/PocketFlow`, MIT @ f74d023f93607b8c3268133339a5e532a949898c):
// 1. Verifies pinned upstream file SHA-256 digests and clean patch application.
// 2. Runs the real PocketFlow AsyncFlow offline across 5 modes:
//    - missing_metadata (verifies HOLD + Unverifiable, zero fabrication)
//    - unfixed_no_wait (fault discovery -> causal localization -> minimizer -> policy sim)
//    - wait_first_280ms (real re-execution verification)
//    - fixed_wait_500ms (real re-execution verification)
//    - wait_all_required (real re-execution verification)
// 3. Verifies JS bridge vs WasmGC parity and writes anonymized aggregate JSON to
//    `_build/eval/external_pocketflow_e2e.json` (zero raw logs committed).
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

// 1. Verify pinned upstream file hashes
for (const entry of meta.pinned_files) {
  const bytes = readFileSync(join(dir, entry.path))
  const sha = createHash('sha256').update(bytes).digest('hex')
  assert.equal(sha, entry.sha256, `Pinned upstream SHA-256 mismatch for ${entry.path}`)
}

// 2. Verify patch applies cleanly to agent_baseline.py (using git apply --check)
const tmpPatchDir = mkdtempSync(join(tmpdir(), 'tl-pf-patch-'))
try {
  const patchPath = join(dir, 'patches/trajectlint_recorder_and_wait_policy.patch')
  const baselineText = readFileSync(join(dir, 'agent_baseline.py'), 'utf8')
  const instrText = readFileSync(join(dir, 'agent_instrumented.py'), 'utf8')
  writeFileSync(join(tmpPatchDir, 'agent_baseline.py'), baselineText)
  const check = spawnSync('git', ['apply', '--check', '-p0', patchPath], {
    cwd: tmpPatchDir,
    encoding: 'utf8',
  })
  assert.equal(check.status, 0, `Patch failed git apply --check: ${check.stderr}`)
  const apply = spawnSync('git', ['apply', '-p0', patchPath], {
    cwd: tmpPatchDir,
    encoding: 'utf8',
  })
  assert.equal(apply.status, 0, `Patch failed git apply: ${apply.stderr}`)
  const patchedText = readFileSync(join(tmpPatchDir, 'agent_baseline.py'), 'utf8').replaceAll('\r\n', '\n')
  assert.equal(patchedText, instrText.replaceAll('\r\n', '\n'), 'Patched baseline must match agent_instrumented.py verbatim')
} finally {
  rmSync(tmpPatchDir, {recursive: true, force: true})
}

// 3. Locate Python 3
function findPython() {
  for (const bin of ['python3', 'python']) {
    const r = spawnSync(bin, ['--version'], {encoding: 'utf8'})
    if (!r.error && r.status === 0 && /Python 3\./.test(r.stdout + r.stderr)) return bin
  }
  throw new Error('Python 3 not found')
}
const pyBin = findPython()
const wasm = createAudit(readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm'))

function runPolicy(policy, runTag) {
  const res = spawnSync(pyBin, [join(dir, 'agent_instrumented.py'), '--policy', policy, '--run-tag', runTag], {
    encoding: 'utf8',
  })
  if (res.status !== 0) {
    throw new Error(`PocketFlow run failed (${policy}): ${res.stderr}`)
  }
  return res.stdout
}

// 4. Execute full lifecycle
const missingJsonl = runPolicy('missing_metadata', 'm0')
const missingAudit = JSON.parse(audit_publishable(missingJsonl))
assert.deepEqual(wasm.strict(missingJsonl), missingAudit)
assert.equal(missingAudit.verdict, 'HOLD')
assert.ok((missingAudit.rule_counts['R08-UNVERIFIABLE-EVIDENCE'] ?? 0) >= 1)

const unfixedJsonl = runPolicy('unfixed_no_wait', 'u0')
const unfixedAudit = JSON.parse(audit_publishable(unfixedJsonl))
assert.deepEqual(wasm.strict(unfixedJsonl), unfixedAudit)
assert.equal(unfixedAudit.verdict, 'HOLD')
assert.equal(unfixedAudit.rule_counts['R08-FUTURE-EVIDENCE'], 2)

// Causal localization
const diag = JSON.parse(diagnose_causal(unfixedJsonl))
assert.deepEqual(wasm.diagnose(unfixedJsonl), diag)
const provViol = diag.trajectories[0].root_causes.find(
  rc => rc.epistemic === 'ProvableViolation' && rc.primary_rule === 'R08-FUTURE-EVIDENCE',
)
assert.ok(provViol, 'expected ProvableViolation for R08-FUTURE-EVIDENCE')

// Minimal reproducer
const mini = JSON.parse(minimize_fault(unfixedJsonl, 'R08-FUTURE-EVIDENCE', 1337))
assert.equal(mini.target_preserved, true)
assert.equal(mini.strict_schema_valid, true)

// Policy simulation
const rp = JSON.parse(replay_wait_partial(unfixedJsonl))
const pol = JSON.parse(compare_policies(unfixedJsonl))
assert.deepEqual(wasm.comparePolicies(unfixedJsonl), pol)
assert.equal(rp.wait_semantics, 'partial_delivery')
const predWf = pol.policies.find(p => p.policy_id === 'wait_first_delivery_280ms')
const predF500 = pol.policies.find(p => p.policy_id === 'fixed_wait_500ms')
const predAll = pol.policies.find(p => p.policy_id === 'wait_all_required')
assert.equal(predWf.late_evidence, 1)
assert.equal(predWf.ready_claims, 1)
assert.equal(predWf.blocked_claims, 1)
assert.equal(predF500.late_evidence, 0)
assert.equal(predAll.late_evidence, 0)

// Real fix & re-execution verification
const wfJsonl = runPolicy('wait_first_280ms', 'wf1')
const wfAudit = JSON.parse(audit_publishable(wfJsonl))
const wfClaims = JSON.parse(compare_policies(wfJsonl)).policies.find(p => p.policy_id === 'immediate_answer')
assert.equal(wfAudit.verdict, 'HOLD')
assert.equal(wfAudit.rule_counts['R08-FUTURE-EVIDENCE'], 1)
assert.equal(wfClaims.ready_claims, 1)
assert.equal(wfClaims.blocked_claims, 1)

const f500Jsonl = runPolicy('fixed_wait_500ms', 'f500')
const f500Audit = JSON.parse(audit_publishable(f500Jsonl))
assert.equal(f500Audit.verdict, 'GO')
assert.equal(f500Audit.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0, 0)

const allJsonl = runPolicy('wait_all_required', 'all1')
const allAudit = JSON.parse(audit_publishable(allJsonl))
assert.equal(allAudit.verdict, 'GO')
assert.equal(allAudit.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0, 0)

const measureWaitMs = jsonl => {
  const row = JSON.parse(jsonl.trim())
  const t0 = Date.parse(row.turns[0].timestamp)
  const tAns = Date.parse(row.turns[1].timestamp)
  return Math.max(0, tAns - t0)
}

const summary = {
  ok: true,
  upstream_url: meta.upstream_url,
  pinned_sha: meta.pinned_sha,
  license: meta.license,
  integration_kind: meta.integration_kind,
  independent_third_party_adoption: 0,
  format_compatibility_only: false,
  fabricated_timestamps: false,
  outbound_messages_or_prs: false,
  patch_verified_clean_apply: true,
  wasm_js_parity: true,
  lifecycle_stages: {
    missing_metadata: {
      verdict: missingAudit.verdict,
      unverifiable_findings: missingAudit.rule_counts['R08-UNVERIFIABLE-EVIDENCE'] ?? 0,
      unverifiable_citations: missingAudit.provenance.unverifiable_citations,
    },
    unfixed_no_wait: {
      verdict: unfixedAudit.verdict,
      late_citations: unfixedAudit.rule_counts['R08-FUTURE-EVIDENCE'],
      root_cause_rule: provViol.primary_rule,
      root_cause_epistemic: provViol.epistemic,
      minimized_calls: mini.minimized_calls,
      target_preserved: mini.target_preserved,
      observed_wait_ms: measureWaitMs(unfixedJsonl),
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
    reexecuted_after_fix: {
      wait_first_280ms: {
        verdict: wfAudit.verdict,
        late_citations: wfAudit.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0,
        ready_claims: wfClaims.ready_claims,
        blocked_claims: wfClaims.blocked_claims,
        observed_wait_ms: measureWaitMs(wfJsonl),
      },
      fixed_wait_500ms: {
        verdict: f500Audit.verdict,
        late_citations: f500Audit.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0,
        observed_wait_ms: measureWaitMs(f500Jsonl),
      },
      wait_all_required: {
        verdict: allAudit.verdict,
        late_citations: allAudit.rule_counts['R08-FUTURE-EVIDENCE'] ?? 0,
        observed_wait_ms: measureWaitMs(allJsonl),
      },
    },
  },
}

// Verify zero raw marker leakage in aggregate output
const rawOut = JSON.stringify(summary)
assert(!/pf_stock_|pf_price_|catalog\.local\.invalid|Item 13/.test(rawOut), 'raw trace marker leaked into aggregate summary')

mkdirSync('_build/eval', {recursive: true})
writeFileSync('_build/eval/external_pocketflow_e2e.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

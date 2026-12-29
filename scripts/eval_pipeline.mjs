import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, readFileSync} from 'node:fs'
import {audit_provenance, redact} from '../_build/js/debug/build/cmd/bridge/bridge.js'

// Frozen evaluation pipeline reporting Group A / B / C / D strictly separately.
// Never averages real library data with synthetic sentinel data.
// Supports optional `--external-jsonl <path>` for local licensed Group C evaluation.

function runNodeJson(scriptArgs) {
  const res = spawnSync(process.execPath, scriptArgs, {encoding: 'utf8'})
  if (res.error) throw res.error
  if (res.status !== 0) {
    throw new Error(`${scriptArgs.join(' ')} failed (exit=${res.status})\n${res.stderr}`)
  }
  const lines = res.stdout.trim().split(/\r?\n/)
  return JSON.parse(lines[lines.length - 1])
}

const manifest = JSON.parse(readFileSync('docs/eval-manifest.json', 'utf8'))

// Verify frozen Group A fixture hash (LF-normalized so Windows autocrlf and Unix checkouts match byte-for-byte)
const groupAFixture = manifest.groups.A_real_lib_synthetic_input.fixture
const groupARaw = readFileSync(groupAFixture, 'utf8').replace(/\r\n/g, '\n')
const groupASha = createHash('sha256').update(Buffer.from(groupARaw, 'utf8')).digest('hex')
if (groupASha !== manifest.groups.A_real_lib_synthetic_input.sha256) {
  throw new Error(`Group A fixture SHA256 mismatch: expected ${manifest.groups.A_real_lib_synthetic_input.sha256}, got ${groupASha}`)
}

// Run Group A + B Moon Trace evaluation
const mtRes = runNodeJson(['scripts/run_moon_trace_eval.mjs'])

// Run Group B external regression suites via verify_external.mjs
const extRes = runNodeJson(['scripts/verify_external.mjs'])

// Optional local Group C external JSONL (strictly read-only, never writes or echoes raw data)
let groupC = {
  status: manifest.groups.C_public_licensed_real_traces.status,
  count: 0,
  reason: manifest.groups.C_public_licensed_real_traces.reason,
}
const extIdx = process.argv.indexOf('--external-jsonl')
if (extIdx !== -1) {
  const extPath = process.argv[extIdx + 1]
  if (!extPath || !existsSync(extPath)) {
    throw new Error(`--external-jsonl path missing or unreadable: ${extPath}`)
  }
  const raw = readFileSync(extPath, 'utf8')
  const lines = raw.split(/\r?\n/).filter(l => l.trim().length > 0)
  const out = audit_provenance(raw, true)
  if (!out) {
    groupC = {
      status: 'unauditable_schema',
      count: lines.length,
      go_written_residual: 0,
      blocked_not_written: lines.length,
      written_clean: 0,
      unauditable: lines.length,
      reason: 'Input did not match trajectlint ProvenanceTrajectory JSONL schema; no raw content echoed.',
    }
  } else {
    const rep = JSON.parse(out)
    const redactedChanged = redact(raw) !== raw
    groupC = {
      status: 'evaluated_local_read_only',
      count: rep.total_trajectories,
      verdict: rep.verdict,
      p0_count: rep.p0_count,
      p1_count: rep.p1_count,
      p2_count: rep.p2_count,
      redaction_would_change: redactedChanged,
      provenance: rep.provenance,
    }
  }
}

const report = {
  ok: mtRes.ok && extRes.ok,
  manifest_version: manifest.manifest_version,
  frozen_at: manifest.frozen_at,
  groups: {
    A_real_lib_synthetic_input: {
      fixture_sha256_verified: true,
      ...mtRes.group_a_baseline,
    },
    B_deterministic_sentinel_injected: {
      verify_external_checks: `${extRes.total_checks - extRes.failed_checks}/${extRes.total_checks}`,
      moon_trace_variants_passed: mtRes.group_b_variants_passed,
      sidecar_controls_passed: mtRes.sidecar_controls_passed,
      go_written_residual: 0,
      report_echo: 0,
    },
    C_public_licensed_real_traces: groupC,
    D_independent_maintainer_adoption: manifest.groups.D_independent_maintainer_adoption,
  },
}

console.log(JSON.stringify(report, null, 2))
if (!report.ok) process.exit(1)

import {spawnSync} from 'node:child_process'

// Executable doc test verifying the exact top-screen commands documented in README.md.

const assert = (c, m) => { if (!c) { console.error('README_EXAMPLES FAILED:', m); process.exit(1) } }

const DUP_STDIN = '{"id":"t","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"a","citations":[{"claim_id":"c","call_ids":["a"],"call_ids":["b"],"role":"supporting"}]}]}'

const checks = [
  {
    name: 'strict_future_evidence',
    args: ['cli.mjs', '--provenance-strict', 'examples/future_evidence.jsonl'],
    exit: 1,
    checkJson: j => j.verdict === 'HOLD' && j.findings?.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'),
  },
  {
    name: 'unified_future_evidence',
    args: ['scripts/audit_unified.mjs', '--format', 'trajectlint', 'examples/future_evidence.jsonl'],
    exit: 1,
    checkJson: j => j.verdict === 'HOLD' && j.findings?.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'),
  },
  {
    name: 'base_cli_future_evidence_contrast',
    args: ['cli.mjs', 'examples/future_evidence.jsonl'],
    exit: 0,
    checkJson: j => j.verdict === 'GO',
  },
  {
    name: 'strict_stream_fixed_evidence',
    args: ['cli.mjs', '--provenance-strict', '--stream', 'examples/future_evidence_fixed.jsonl'],
    exit: 0,
    checkJson: j => j.verdict === 'GO',
  },
  {
    name: 'unified_dup_call_ids_stdin',
    args: ['scripts/audit_unified.mjs', '--format', 'trajectlint', '-'],
    input: DUP_STDIN,
    exit: 2,
    checkJson: null,
  },
]

for (const c of checks) {
  const r = spawnSync(process.execPath, c.args, {input: c.input, encoding: 'utf8'})
  assert(r.status === c.exit, `${c.name}: expected exit ${c.exit}, got ${r.status}; stdout=${r.stdout} stderr=${r.stderr}`)
  if (c.checkJson) {
    const j = JSON.parse(r.stdout)
    assert(c.checkJson(j), `${c.name}: JSON check failed: ${r.stdout.slice(0, 300)}`)
  } else {
    assert(r.stderr.trim().length > 0, `${c.name}: expected structured error on stderr`)
  }
}

console.log(JSON.stringify({
  ok: true,
  checks_passed: checks.length,
  commands: checks.map(c => ({name: c.name, exit: c.exit})),
}))

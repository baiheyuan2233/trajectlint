import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

// Automated tests for per-line multi-format eval_pipeline.mjs:
// - mixed.jsonl (1 trajectlint GO + 1 moon_trace HOLD)
// - blank lines, malformed JSON, duplicate top-level keys
// - --require-external-coverage exits non-zero when external coverage is missing/incomplete
// - input file immutability & zero raw echo

const assert = (c, m) => { if (!c) { console.error('EVAL_PIPELINE_TEST FAILED:', m); process.exit(1) } }
const dir = mkdtempSync(join(tmpdir(), 'tl-eval-test-'))

function run(args) {
  const res = spawnSync(process.execPath, ['scripts/eval_pipeline.mjs', ...args], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
  if (res.error) throw res.error
  return {status: res.status, stdout: res.stdout, stderr: res.stderr, json: res.stdout ? JSON.parse(res.stdout) : null}
}

try {
  const tlGood = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8').trim()
  const mtOne = readFileSync('integration/moon_trace/fixtures/batch.jsonl', 'utf8').split(/\r?\n/)[0].trim()

  // 1. Mixed valid lines (mirrors review-fc266b7/mixed.jsonl)
  const mixedFile = join(dir, 'mixed.jsonl')
  const mixedContent = `${tlGood}\n${mtOne}\n`
  writeFileSync(mixedFile, mixedContent, 'utf8')
  const sha0 = createHash('sha256').update(readFileSync(mixedFile)).digest('hex')
  const r1 = run(['--external-jsonl', mixedFile, '--require-external-coverage'])
  const sha1 = createHash('sha256').update(readFileSync(mixedFile)).digest('hex')
  assert(r1.status === 0 && r1.json?.ok === true, `mixed expected exit 0, got ${r1.status}`)
  assert(sha0 === sha1 && r1.json.groups.C_public_licensed_real_traces.input_unchanged === true, 'input mutated')
  const c1 = r1.json.groups.C_public_licensed_real_traces
  assert(c1.coverage.audited_lines === 2 && c1.coverage.unauditable_lines === 0, `expected 2 audited 0 unauditable`)
  assert(c1.audit_verdict === 'HOLD', `expected HOLD because moon_trace line has IP`)
  assert(c1.go_written_residual === null && c1.blocked_not_written === null && c1.written_clean === null, 'read-only metrics must be null')
  assert(c1.external_eval_complete === true, 'mixed valid lines should be complete')
  assert(!r1.stdout.includes('192.0.2.45') && !r1.stdout.includes('trace_ed214730'), 'must not echo raw IDs/IPs')

  // 2. Group B must report real observed residual/echo counts from verify_external
  const b = r1.json.groups.B_deterministic_sentinel_injected
  assert(b.suites_with_residual_echo_counts === 8 && b.suite_rows_denominator === 108, `unexpected Group B denominator: ${JSON.stringify(b)}`)
  assert(b.observed_residual_count === 0 && b.observed_echo_count === 0, `unexpected Group B residual/echo`)

  // 3. Blank line + malformed JSON + duplicate top-level key
  const dirtyFile = join(dir, 'dirty.jsonl')
  const dupLine = '{"id":"d1","id":"d2","overall_status":"success","turns":[]}'
  writeFileSync(dirtyFile, `\nnot-json\n${dupLine}\n${tlGood}\n`, 'utf8')
  const r2 = run(['--external-jsonl', dirtyFile, '--require-external-coverage'])
  assert(r2.status === 1 && r2.json?.runner_ok === true && r2.json?.ok === false, 'incomplete external must exit 1 with --require-external-coverage')
  const c2 = r2.json.groups.C_public_licensed_real_traces
  assert(c2.coverage.blank_lines >= 1 && c2.coverage.unauditable_lines === 1 && c2.coverage.duplicate_key_lines === 1 && c2.coverage.audited_lines === 2, `unexpected dirty coverage: ${JSON.stringify(c2.coverage)}`)
  assert(c2.external_eval_complete === false, 'dirty file must not be marked complete')

  // 4. --require-external-coverage without --external-jsonl must exit non-zero
  const r3 = run(['--require-external-coverage'])
  assert(r3.status === 1 && r3.json?.runner_ok === true && r3.json?.ok === false, 'missing external file must exit 1 with --require-external-coverage')

  console.log(JSON.stringify({ok: true, checks_passed: 4}))
} finally {
  rmSync(dir, {recursive: true, force: true})
}

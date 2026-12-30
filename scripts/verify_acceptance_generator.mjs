import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

// Comprehensive negative & positive tests for tamper-proof `scripts/generate_acceptance_manifest.mjs` (16 cases).

const assert = (c, m) => { if (!c) { console.error('ACCEPTANCE_GEN_TEST FAILED:', m); process.exit(1) } }
const plan = JSON.parse(readFileSync('docs/acceptance-plan.json', 'utf8'))
const canonicalSort = v => Array.isArray(v) ? v.map(canonicalSort) : (v && typeof v === 'object')
  ? Object.fromEntries(Object.keys(v).sort().map(k => [k, canonicalSort(v[k])])) : v
const planSha = createHash('sha256').update(JSON.stringify(canonicalSort(plan)), 'utf8').digest('hex')
const sha = '1111111111111111111111111111111111111111'
const runId = 'test-run-1'
const tmp = mkdtempSync(join(tmpdir(), 'tl-acc-gen-'))

function goodCountsFor(s) {
  if (s.parser === 'moon_test') return {total: 10, passed: 10, failed: 0}
  if (s.parser === 'node_test') return {passed: 11, failed: 0, skipped: 0, cancelled: 0}
  if (s.parser === 'verify_external') return {ok: true, total_checks: 13, failed_checks: 0, review_rows: 108, residual_count: 0, echo_count: 0, unexpected_fails: 0}
  const obj = {ok: true}
  for (const [k, v] of Object.entries(s.required_counts?.min_fields ?? {})) obj[k] = v
  for (const [k, v] of Object.entries(s.required_counts?.exact_fields ?? {})) obj[k] = v
  return obj
}

function seedAll(dir, override = () => null) {
  mkdirSync(dir, {recursive: true})
  for (const s of plan.required_suites) {
    const ov = override(s)
    if (ov === 'SKIP') continue
    if (typeof ov === 'string') { writeFileSync(join(dir, `${s.id}.json`), ov, 'utf8'); continue }
    const base = {
      schema_version: '3.0',
      id: s.id,
      plan_sha256: planSha,
      run_id: runId,
      git_sha: sha,
      git_dirty: false,
      command: s.cmd.join(' '),
      cmd_args: s.cmd,
      cwd: s.cwd ?? '.',
      parser: s.parser,
      toolchain: {moon: 'moon-test', node: process.version, platform: process.platform, arch: process.arch},
      archives: {mooncakes_library_zip: null, standalone_cli_zip: null},
      exit_code: 0,
      parsed_ok: true,
      counts: goodCountsFor(s),
      observed_exceptions: s.parser === 'verify_external' ? ['R02', 'R03'] : [],
    }
    writeFileSync(join(dir, `${s.id}.json`), JSON.stringify({...base, ...ov}), 'utf8')
  }
}

function invoke(resultsDir, outFile, extraArgs = []) {
  const args = ['scripts/generate_acceptance_manifest.mjs', '--results-dir', resultsDir, '--out', outFile, '--synthetic-test-sha', sha, '--strict', ...extraArgs]
  const r = spawnSync(process.execPath, args, {encoding: 'utf8'})
  return {status: r.status, manifest: JSON.parse(readFileSync(outFile, 'utf8'))}
}

try {
  let passed = 0
  const check = (cond, label) => { assert(cond, label); passed++ }

  // 1. Empty dir -> all not_run
  const d1 = join(tmp, 'empty'); mkdirSync(d1)
  const r1 = invoke(d1, join(tmp, 'o1.json'))
  check(r1.status === 1 && r1.manifest.summary.not_run === plan.required_suites.length && !r1.manifest.summary.overall_ok, 'empty_dir')

  // 2. Deliberate failing suite
  const d2 = join(tmp, 'fail'); seedAll(d2, s => s.id === 'cli_test_mjs' ? {exit_code: 1, parsed_ok: false} : null)
  const r2 = invoke(d2, join(tmp, 'o2.json'))
  check(r2.status === 1 && r2.manifest.summary.failed === 1, 'deliberate_fail')

  // 3. Truncated JSON
  const d3 = join(tmp, 'trunc'); seedAll(d3, s => s.id === 'verify_parity_mjs' ? '{"id":"verify_parity_mjs","exit_' : null)
  const r3 = invoke(d3, join(tmp, 'o3.json'))
  check(r3.status === 1 && r3.manifest.summary.failed === 1, 'truncated_json')

  // 4. Stale SHA
  const d4 = join(tmp, 'stale'); seedAll(d4, s => s.id === 'moon_test_js' ? {git_sha: '0'.repeat(40)} : null)
  const r4 = invoke(d4, join(tmp, 'o4.json'))
  check(r4.status === 1 && r4.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'stale_git_sha', 'stale_sha')

  // 5. Missing suite
  const d5 = join(tmp, 'miss'); seedAll(d5, s => s.id === 'verify_scale_curve_gate_mjs' ? 'SKIP' : null)
  const r5 = invoke(d5, join(tmp, 'o5.json'))
  check(r5.status === 1 && r5.manifest.summary.not_run === 1, 'missing_suite')

  // 6. Different suite id inside file
  const d6 = join(tmp, 'diffid'); seedAll(d6, s => s.id === 'moon_test_js' ? {id: 'other_suite'} : null)
  const r6 = invoke(d6, join(tmp, 'o6.json'))
  check(r6.status === 1 && r6.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'suite_id_mismatch', 'suite_id_mismatch')

  // 7. Wrong command
  const d7 = join(tmp, 'wcmd'); seedAll(d7, s => s.id === 'moon_test_js' ? {command: 'moon test --target wasm'} : null)
  const r7 = invoke(d7, join(tmp, 'o7.json'))
  check(r7.status === 1 && r7.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'command_mismatch', 'command_mismatch')

  // 8. Wrong cwd
  const d8 = join(tmp, 'wcwd'); seedAll(d8, s => s.id === 'moon_test_js' ? {cwd: 'integration/openhands'} : null)
  const r8 = invoke(d8, join(tmp, 'o8.json'))
  check(r8.status === 1 && r8.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'cwd_mismatch', 'cwd_mismatch')

  // 9. Wrong parser
  const d9 = join(tmp, 'wparse'); seedAll(d9, s => s.id === 'moon_test_js' ? {parser: 'json_ok_last_line'} : null)
  const r9 = invoke(d9, join(tmp, 'o9.json'))
  check(r9.status === 1 && r9.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'parser_mismatch', 'parser_mismatch')

  // 10. Contradictory moon_test counts (73 total, 72 passed, 1 failed) with parsed_ok=true
  const d10 = join(tmp, 'contra'); seedAll(d10, s => s.id === 'moon_test_js' ? {counts: {total: 73, passed: 72, failed: 1}} : null)
  const r10 = invoke(d10, join(tmp, 'o10.json'))
  check(r10.status === 1 && r10.manifest.summary.failed === 1, 'contradictory_counts')

  // 11. Null counts
  const d11 = join(tmp, 'nocount'); seedAll(d11, s => s.id === 'moon_test_js' ? {counts: null} : null)
  const r11 = invoke(d11, join(tmp, 'o11.json'))
  check(r11.status === 1 && r11.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'missing_counts', 'no_counts')

  // 12. JSON ok-only missing required fields
  const d12 = join(tmp, 'okonly'); seedAll(d12, s => s.id === 'verify_parity_mjs' ? {counts: {ok: true}} : null)
  const r12 = invoke(d12, join(tmp, 'o12.json'))
  check(r12.status === 1 && r12.manifest.summary.failed === 1, 'json_ok_only')

  // 13. Dirty git source
  const d13 = join(tmp, 'dirty'); seedAll(d13, s => s.id === 'moon_test_js' ? {git_dirty: true} : null)
  const r13 = invoke(d13, join(tmp, 'o13.json'))
  check(r13.status === 1 && r13.manifest.any_dirty === true && r13.manifest.summary.release_eligible === false, 'dirty_source')

  // 14. Wrong platform & mismatched run_id
  const d14 = join(tmp, 'wplat'); seedAll(d14, s => s.id === 'moon_test_js' ? {toolchain: {moon: 'x', node: 'x', platform: 'fakeos', arch: 'x64'}} : null)
  check(invoke(d14, join(tmp, 'o14.json')).status === 1, 'wrong_platform')
  const d14b = join(tmp, 'wrun'); seedAll(d14b, s => s.id === 'moon_test_js' ? {run_id: 'different-run'} : null)
  check(invoke(d14b, join(tmp, 'o14b.json')).status === 1, 'mismatched_run_id')

  // 15. Undeclared exception & missing node skipped counter
  const d15 = join(tmp, 'uex'); seedAll(d15, s => s.id === 'verify_external_mjs' ? {observed_exceptions: ['R02', 'R99']} : null)
  check(invoke(d15, join(tmp, 'o15.json')).status === 1, 'undeclared_exception')
  const d15b = join(tmp, 'nskip'); seedAll(d15b, s => s.id === 'cli_test_mjs' ? {counts: {passed: 11, failed: 0, cancelled: 0}} : null)
  check(invoke(d15b, join(tmp, 'o15b.json')).status === 1, 'missing_node_skipped')

  // 16. Valid synthetic all-pass (synthetic_test_mode=true -> release_eligible MUST remain false!)
  const d16 = join(tmp, 'ok'); seedAll(d16)
  const r16 = invoke(d16, join(tmp, 'o16.json'), ['--allow-dirty'])
  check(r16.status === 0 && r16.manifest.summary.checks_ok === true && r16.manifest.summary.declared_exception === 1 && r16.manifest.summary.release_eligible === false, 'valid_synthetic')

  console.log(JSON.stringify({ok: true, checks_passed: passed, required_suites: plan.required_suites.length}))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

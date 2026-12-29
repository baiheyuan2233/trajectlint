import {spawnSync} from 'node:child_process'
import {mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

// Negative & positive unit tests for evidence-driven `scripts/generate_acceptance_manifest.mjs`:
// 1. Empty results dir -> ALL suites `not_run`, `overall_ok: false`, `--strict` exits 1.
// 2. Deliberate failing suite -> `status: failed`, `overall_ok: false`.
// 3. Truncated/corrupt result JSON -> `status: failed`, `overall_ok: false`.
// 4. Stale git SHA -> `status: failed` (`stale_git_sha`), `overall_ok: false`.
// 5. Missing one required suite -> `not_run`, `overall_ok: false`.
// 6. All required suites passed at exact SHA -> `overall_ok: true`, `--strict` exits 0.

const assert = (c, m) => { if (!c) { console.error('ACCEPTANCE_GEN_TEST FAILED:', m); process.exit(1) } }
const plan = JSON.parse(readFileSync('docs/acceptance-plan.json', 'utf8'))
const sha = '1111111111111111111111111111111111111111'
const tmp = mkdtempSync(join(tmpdir(), 'tl-acc-gen-'))

function invoke(resultsDir, outFile, strict = true) {
  const args = ['scripts/generate_acceptance_manifest.mjs', '--results-dir', resultsDir, '--out', outFile, '--expected-sha', sha]
  if (strict) args.push('--strict')
  const r = spawnSync(process.execPath, args, {encoding: 'utf8'})
  return {status: r.status, manifest: JSON.parse(readFileSync(outFile, 'utf8'))}
}

try {
  // 1. Empty results dir
  const d1 = join(tmp, 'empty')
  mkdirSync(d1)
  const r1 = invoke(d1, join(tmp, 'out1.json'))
  assert(r1.status === 1 && !r1.manifest.summary.overall_ok && r1.manifest.summary.not_run === plan.required_suites.length && r1.manifest.summary.passed === 0,
    `empty dir must report all not_run: ${JSON.stringify(r1.manifest.summary)}`)

  // Helper to seed all passed
  const seedAll = (dir, override = () => null) => {
    mkdirSync(dir, {recursive: true})
    for (const s of plan.required_suites) {
      const ov = override(s)
      if (ov === 'SKIP') continue
      if (typeof ov === 'string') { writeFileSync(join(dir, `${s.id}.json`), ov, 'utf8'); continue }
      writeFileSync(join(dir, `${s.id}.json`), JSON.stringify({
        id: s.id, git_sha: sha, command: s.cmd.join(' '), exit_code: 0, parsed_ok: true, counts: {ok: true}, ...ov,
      }))
    }
  }

  // 2. Deliberate failing suite
  const d2 = join(tmp, 'fail')
  seedAll(d2, s => s.id === 'cli_test_mjs' ? {exit_code: 1, parsed_ok: false} : null)
  const r2 = invoke(d2, join(tmp, 'out2.json'))
  assert(r2.status === 1 && r2.manifest.summary.failed === 1 && !r2.manifest.summary.overall_ok, 'deliberate failure must fail')

  // 3. Truncated JSON
  const d3 = join(tmp, 'trunc')
  seedAll(d3, s => s.id === 'verify_parity_mjs' ? '{"id":"verify_parity_mjs","exit_' : null)
  const r3 = invoke(d3, join(tmp, 'out3.json'))
  assert(r3.status === 1 && r3.manifest.summary.failed === 1, 'truncated JSON must fail')

  // 4. Stale SHA
  const d4 = join(tmp, 'stale')
  seedAll(d4, s => s.id === 'moon_test_js' ? {git_sha: '0000000000000000000000000000000000000000'} : null)
  const r4 = invoke(d4, join(tmp, 'out4.json'))
  assert(r4.status === 1 && r4.manifest.suites.find(x => x.id === 'moon_test_js').reason === 'stale_git_sha', 'stale SHA must fail')

  // 5. Missing one required suite
  const d5 = join(tmp, 'missing')
  seedAll(d5, s => s.id === 'verify_scale_curve_gate_mjs' ? 'SKIP' : null)
  const r5 = invoke(d5, join(tmp, 'out5.json'))
  assert(r5.status === 1 && r5.manifest.summary.not_run === 1, 'missing required suite must be not_run')

  // 6. All valid passed
  const d6 = join(tmp, 'ok')
  seedAll(d6)
  const r6 = invoke(d6, join(tmp, 'out6.json'))
  assert(r6.status === 0 && r6.manifest.summary.overall_ok === true && r6.manifest.summary.declared_exception === 1,
    `valid passed dir failed: ${JSON.stringify(r6.manifest.summary)}`)

  console.log(JSON.stringify({ok: true, checks_passed: 6, required_suites: plan.required_suites.length}))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

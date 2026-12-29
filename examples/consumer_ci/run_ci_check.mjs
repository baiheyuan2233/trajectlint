import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Minimal self-built CI consumer verifying 4 release-gate outcomes using the unpacked
// standalone offline CLI archive (no workspace, no npm install, no network):
//   1. Clean trajectory             -> exit 0 (GO)
//   2. Cross-turn future citation   -> exit 1 (HOLD, R08-FUTURE-EVIDENCE)
//   3. Privacy residual (email)     -> exit 1 (HOLD, R06-PII-EMAIL, zero echo)
//   4. Structural / schema error    -> exit 2 (structured stderr error)
// NOTE: This is a self-built consumer example. External third-party adoption remains 0.

const assert = (c, m) => { if (!c) { console.error('CONSUMER_CI FAILED:', m); process.exit(1) } }
const repoRoot = resolve(import.meta.dirname, '../..')
const ver = readFileSync(resolve(repoRoot, 'moon.mod'), 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const zipPath = resolve(repoRoot, `_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(zipPath), `CLI bundle not built yet: ${zipPath}`)

const base = mkdtempSync(join(tmpdir(), 'tl-consumer-ci-'))
try {
  const dist = join(base, 'dist')
  const work = join(base, 'work')
  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', zipPath, dist], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', zipPath, dist], {encoding: 'utf8'})
  assert(ex.status === 0, `extract failed: ${ex.stderr}`)

  // Run inside a CommonJS parent project to verify zero ESM/CJS conflict in real CI consumers
  const workDir = join(base, 'app')
  writeFileSync(join(base, 'package.json'), JSON.stringify({type: 'commonjs'}))
  const cli = join(dist, 'cli.mjs')
  const run = (input) => {
    const r = spawnSync(process.execPath, [cli, '--provenance-strict', '-'], {cwd: base, input, encoding: 'utf8'})
    let json = null
    try { json = JSON.parse((r.stdout || r.stderr).trim()) } catch {}
    return {status: r.status, json, combined: (r.stdout || '') + (r.stderr || '')}
  }

  const clean = readFileSync(resolve(repoRoot, 'examples/future_evidence_fixed.jsonl'), 'utf8')
  const future = readFileSync(resolve(repoRoot, 'examples/future_evidence.jsonl'), 'utf8')
  const privacyObj = JSON.parse(clean)
  const sentinel = 'ci-leak@corp.invalid'
  privacyObj.turns[0].content = `Contact ${sentinel} before deploy.`
  const badStruct = '{malformed-json'

  const rClean = run(clean)
  assert(rClean.status === 0 && rClean.json?.verdict === 'GO', `clean failed: ${rClean.status}`)

  const rFuture = run(future)
  assert(rFuture.status === 1 && rFuture.json?.verdict === 'HOLD' && rFuture.json.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'), `future failed: ${rFuture.status}`)

  const rPrivacy = run(JSON.stringify(privacyObj))
  assert(rPrivacy.status === 1 && rPrivacy.json?.verdict === 'HOLD' && rPrivacy.json.findings.some(f => f.rule_id === 'R06-PII-EMAIL') && !rPrivacy.combined.includes(sentinel), `privacy failed: ${rPrivacy.status}`)

  const rBad = run(badStruct)
  assert(rBad.status === 2 && !rBad.combined.includes(badStruct), `structural error failed: ${rBad.status}`)

  console.log(JSON.stringify({
    ok: true,
    consumer_kind: 'self_built_ci_example',
    external_third_party_adoption: 0,
    parent_package_type: 'commonjs',
    outcomes: {
      clean: {exit: rClean.status, verdict: rClean.json.verdict},
      future_evidence: {exit: rFuture.status, verdict: rFuture.json.verdict},
      privacy_residual: {exit: rPrivacy.status, verdict: rPrivacy.json.verdict},
      structural_error: {exit: rBad.status},
    },
  }))
} finally {
  rmSync(base, {recursive: true, force: true})
}

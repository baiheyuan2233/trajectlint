import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, unlinkSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Offline standalone CLI bundle verification & cross-project compatibility matrix:
// - Extracts `_build/publish/trajectlint-cli-<ver>.zip` into external temp dirs with CJK + spaces
// - Zero NODE_PATH, zero moon.work, zero npm install
// - Tests ALL 3 parent package.json modes: `commonjs`, `module`, `none`
//   × all 3 formats (`trajectlint`, `moon_trace`, `openhands`), `--stream`, `--sidecar` (clean GO & privacy HOLD),
//   `stdin`, malformed/error inputs (exit 2, zero raw path / sentinel echo)
// - Tamper checks: deleting a `.mjs` bridge (must exit 2, NO fallback to repo),
//   corrupted manifest.json, and 1-byte flip SHA-256 mismatch detection.

const assert = (c, m) => { if (!c) { console.error('CLI_BUNDLE_VERIFY FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const zipPath = resolve(`_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(zipPath), `archive missing: ${zipPath}`)

export function verifyManifestHashes(bundleDir) {
  const mPath = join(bundleDir, 'manifest.json')
  if (!existsSync(mPath)) throw new Error('manifest.json missing')
  const manifest = JSON.parse(readFileSync(mPath, 'utf8'))
  if (manifest.included_in_mooncakes !== false) throw new Error('manifest must declare included_in_mooncakes=false')
  if (manifest.fallback_to_repo_bridges !== false) throw new Error('manifest must declare fallback_to_repo_bridges=false')
  if (!manifest.files_sha256 || typeof manifest.files_sha256 !== 'object') throw new Error('manifest files_sha256 missing')
  for (const [rel, expectedSha] of Object.entries(manifest.files_sha256)) {
    const p = join(bundleDir, rel)
    if (!existsSync(p)) throw new Error(`missing bundled file: ${rel}`)
    const actualSha = createHash('sha256').update(readFileSync(p)).digest('hex')
    if (actualSha !== expectedSha) throw new Error(`SHA mismatch for ${rel}`)
  }
  return manifest
}

function unzip(srcZip, dstDir) {
  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', srcZip, dstDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', srcZip, dstDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)
}

const baseDir = mkdtempSync(join(tmpdir(), '发布 lab '))
const envClean = {...process.env}
delete envClean.NODE_PATH

try {
  // Prepare synthetic test fixtures in external data dir
  const dataDir = join(baseDir, 'data fixtures')
  mkdirSync(dataDir, {recursive: true})
  const tlGoodFile = join(dataDir, 'good.jsonl')
  writeFileSync(tlGoodFile, readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))
  const tlBadFile = join(dataDir, 'future.jsonl')
  writeFileSync(tlBadFile, readFileSync('examples/future_evidence.jsonl', 'utf8'))

  const tr = JSON.parse(readFileSync('integration/moon_trace/fixtures/batch.jsonl', 'utf8').split(/\r?\n/)[0])
  tr.end_time_ms = tr.spans.span_1.end_time_ms
  tr.spans.span_1.input = 'clean'
  tr.spans.span_1.output = 'clean root output sufficiently long for audit checks.'
  tr.spans.span_2.input = 'clean'
  tr.spans.span_2.output = 'clean tool output sufficiently long for sidecar binding.'
  const sp2 = tr.spans.span_2
  const trFile = join(dataDir, 'trace.json')
  const scFile = join(dataDir, 'sidecar.json')
  writeFileSync(trFile, JSON.stringify(tr))
  writeFileSync(scFile, JSON.stringify({
    trace_id: tr.id,
    turns: [{role: 'assistant', turn_index: 1, timestamp: new Date(sp2.end_time_ms + 2000).toISOString(), citations: [{claim_id: 'c1', span_ids: [sp2.id], role: 'supporting'}]}],
    span_bindings: [{span_id: sp2.id, expected_tool_name: sp2.name, expected_end_time_ms: sp2.end_time_ms, delivered_at: new Date(sp2.end_time_ms + 1000).toISOString()}],
  }))
  const SENTINEL = 'leak_sentinel@audit.invalid'
  const trDirty = structuredClone(tr)
  trDirty.spans.span_2.input = SENTINEL
  const ohFile = join(dataDir, 'oh.jsonl')
  writeFileSync(ohFile, JSON.stringify({trajectory: [{action: 'run', message: 'clean synthetic event', content: 'clean body', extras: {}}]}) + '\n')

  let matrixChecks = 0
  let manifestRef = null

  // 1. Cross-project compatibility matrix: commonjs / module / none
  for (const parentType of ['commonjs', 'module', 'none']) {
    const cwd = join(baseDir, `parent_${parentType}`)
    const dist = join(cwd, 'dist')
    mkdirSync(cwd, {recursive: true})
    if (parentType !== 'none') {
      writeFileSync(join(cwd, 'package.json'), JSON.stringify({type: parentType}))
    }
    unzip(zipPath, dist)
    manifestRef = verifyManifestHashes(dist)
    for (const bName of ['bridges/trajectlint.mjs', 'bridges/moon_trace.mjs', 'bridges/openhands.mjs', 'package.json']) {
      assert(existsSync(join(dist, bName)), `missing ${bName} in bundle`)
    }

    const run = (entry, args, input) => {
      const r = spawnSync(process.execPath, [join(dist, entry), ...args], {cwd, env: envClean, input, encoding: 'utf8'})
      if (r.error) throw r.error
      let stdoutJson = null
      let stderrJson = null
      try { if (r.stdout.trim()) stdoutJson = JSON.parse(r.stdout.trim()) } catch {}
      try { if (r.stderr.trim()) stderrJson = JSON.parse(r.stderr.trim()) } catch {}
      return {status: r.status, stdout: r.stdout, stderr: r.stderr, stdoutJson, stderrJson, combined: (r.stdout || '') + (r.stderr || '')}
    }

    const cGood = run('cli.mjs', ['--provenance-strict', tlGoodFile])
    assert(cGood.status === 0 && cGood.stdoutJson?.verdict === 'GO' && !cGood.stderr.includes('Warning:'), `[${parentType}] cli good failed: ${cGood.status} ${cGood.stderr}`)
    const cStreamHold = run('cli.mjs', ['--stream', '--provenance-strict', tlBadFile])
    assert(cStreamHold.status === 1 && cStreamHold.stdoutJson?.verdict === 'HOLD', `[${parentType}] cli --stream future failed`)
    const cStdinGo = run('cli.mjs', ['--stream', '-'], readFileSync(tlBadFile, 'utf8'))
    assert(cStdinGo.status === 0 && cStdinGo.stdoutJson?.verdict === 'GO', `[${parentType}] cli --stream stdin default failed`)
    const cBadSchema = run('cli.mjs', ['--provenance-strict', '-'], '{"id":"' + SENTINEL + '","turns":[]}')
    assert(cBadSchema.status === 2 && !cBadSchema.stdout.trim() && cBadSchema.stderrJson?.error && !cBadSchema.combined.includes(SENTINEL), `[${parentType}] bad schema failed`)
    const cConflict = run('cli.mjs', ['--stream', '--otlp', tlGoodFile])
    assert(cConflict.status === 2 && !cConflict.stdout.trim() && cConflict.stderrJson?.error, `[${parentType}] conflict failed`)
    const cMissing = run('cli.mjs', [join(dataDir, 'no_such_file.jsonl')])
    assert(cMissing.status === 2 && !cMissing.stdout.trim() && !cMissing.combined.includes('no_such_file.jsonl'), `[${parentType}] missing file leaked path or wrong exit`)

    const uTl = run('audit_unified.mjs', [tlGoodFile])
    assert(uTl.status === 0 && uTl.stdoutJson?.verdict === 'GO', `[${parentType}] unified trajectlint failed`)
    const uPairGo = run('audit_unified.mjs', ['--format', 'moon_trace', '--sidecar', scFile, trFile])
    assert(uPairGo.status === 0 && uPairGo.stdoutJson?.publishable === true, `[${parentType}] unified paired GO failed`)
    const uPairHold = run('audit_unified.mjs', ['--format', 'moon_trace', '--sidecar', scFile, '-'], JSON.stringify(trDirty))
    assert(uPairHold.status === 1 && uPairHold.stdoutJson?.verdict === 'HOLD' && uPairHold.stdoutJson?.publishable === false && !uPairHold.combined.includes(SENTINEL), `[${parentType}] unified privacy+pair HOLD failed`)
    const uOh = run('audit_unified.mjs', ['--format', 'openhands', ohFile])
    assert(uOh.status === 0 && uOh.stdoutJson?.privacy_verdict === 'GO', `[${parentType}] unified openhands failed`)
    const uBad1 = run('audit_unified.mjs', ['--sidecar', tlGoodFile, tlGoodFile])
    assert(uBad1.status === 2 && !uBad1.stdout.trim() && uBad1.stderrJson?.error, `[${parentType}] invalid sidecar format combo failed`)
    const uBad2 = run('audit_unified.mjs', [tlGoodFile, '--sidecar'])
    assert(uBad2.status === 2 && !uBad2.stdout.trim() && uBad2.stderrJson?.error, `[${parentType}] missing --sidecar value failed`)
    matrixChecks += 12
  }

  // 2. Tamper & no-repo-fallback tests
  const tamperDir = join(baseDir, 'tamper')
  unzip(zipPath, tamperDir)
  // (a) Delete bridge -> both cli.mjs & audit_unified.mjs MUST exit 2 with empty stdout & no path echo
  unlinkSync(join(tamperDir, 'bridges/trajectlint.mjs'))
  let threwDel = false
  try { verifyManifestHashes(tamperDir) } catch { threwDel = true }
  assert(threwDel, 'manifest verifier must fail on deleted bridge')
  const rDelCli = spawnSync(process.execPath, [join(tamperDir, 'cli.mjs'), '--provenance-strict', tlGoodFile], {cwd: baseDir, env: envClean, encoding: 'utf8'})
  assert(rDelCli.status === 2 && !rDelCli.stdout.trim() && !rDelCli.stderr.includes(tamperDir), `deleted bridge cli must exit 2 without path leak: ${rDelCli.status} ${rDelCli.stderr}`)
  const rDelUni = spawnSync(process.execPath, [join(tamperDir, 'audit_unified.mjs'), tlGoodFile], {cwd: baseDir, env: envClean, encoding: 'utf8'})
  assert(rDelUni.status === 2 && !rDelUni.stdout.trim() && !rDelUni.stderr.includes(tamperDir), `deleted bridge unified must exit 2 without path leak`)

  // (b) 1-byte flip tamper detection
  const flipDir = join(baseDir, 'flip')
  unzip(zipPath, flipDir)
  const target = join(flipDir, 'CLI-README.md')
  const buf = readFileSync(target)
  buf[0] = buf[0] ^ 0x01
  writeFileSync(target, buf)
  let threwFlip = false
  try { verifyManifestHashes(flipDir) } catch { threwFlip = true }
  assert(threwFlip, 'manifest verifier must fail on 1-byte flip')

  // (c) Corrupt manifest.json
  writeFileSync(join(flipDir, 'manifest.json'), '{not-valid-json')
  let threwManifest = false
  try { verifyManifestHashes(flipDir) } catch { threwManifest = true }
  assert(threwManifest, 'manifest verifier must fail on corrupt manifest.json')

  // 3. Verbatim zero-repo quickstart commands executed inside unpacked bundle directory
  const qsDir = join(baseDir, 'quickstart_unpacked')
  unzip(zipPath, qsDir)
  assert(existsSync(join(qsDir, 'examples/future_evidence.jsonl')), 'bundled future_evidence.jsonl missing')
  assert(existsSync(join(qsDir, 'examples/future_evidence_fixed.jsonl')), 'bundled future_evidence_fixed.jsonl missing')
  const qsHold = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '--stream', 'examples/future_evidence.jsonl'], {cwd: qsDir, env: envClean, encoding: 'utf8'})
  assert(qsHold.status === 1 && JSON.parse(qsHold.stdout).verdict === 'HOLD', `quickstart future failed: ${qsHold.status}`)
  const qsGo = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '--stream', 'examples/future_evidence_fixed.jsonl'], {cwd: qsDir, env: envClean, encoding: 'utf8'})
  assert(qsGo.status === 0 && JSON.parse(qsGo.stdout).verdict === 'GO', `quickstart fixed failed: ${qsGo.status}`)
  const dupStdin = '{"id":"t","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"a","citations":[{"claim_id":"c","call_ids":["a"],"call_ids":["b"],"role":"supporting"}]}]}'
  const qsDup = spawnSync(process.execPath, ['audit_unified.mjs', '--format', 'trajectlint', '-'], {cwd: qsDir, env: envClean, input: dupStdin, encoding: 'utf8'})
  assert(qsDup.status === 2 && !qsDup.stdout.trim() && JSON.parse(qsDup.stderr).error, `quickstart dup failed: ${qsDup.status}`)

  console.log(JSON.stringify({
    ok: true,
    bundle: manifestRef.bundle,
    node_version_verified: process.version,
    parent_types_tested: ['commonjs', 'module', 'none'],
    files_verified: Object.keys(manifestRef.files_sha256).length,
    matrix_checks_passed: matrixChecks,
    tamper_checks_passed: 5,
    quickstart_checks_passed: 3,
  }))
} finally {
  rmSync(baseDir, {recursive: true, force: true})
}

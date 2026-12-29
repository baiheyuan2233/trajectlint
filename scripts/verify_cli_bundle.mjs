import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Extracts `_build/publish/trajectlint-cli-<ver>.zip` into a fresh empty directory WITH SPACES
// outside the repository (zero moon.work!), verifies all manifest.json SHA-256 hashes,
// and smoke-tests all 3 formats, --stream, --sidecar (clean GO + privacy HOLD), stdin,
// missing file (exit 2), and conflicting flags (exit 2) from a separate external CWD.

const assert = (c, m) => { if (!c) { console.error('CLI_BUNDLE_VERIFY FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const zipPath = resolve(`_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(zipPath), `archive missing: ${zipPath}`)

const bundleDir = mkdtempSync(join(tmpdir(), 'tl cli bundle dir-'))
const cwdDir = mkdtempSync(join(tmpdir(), 'tl external cwd-'))
try {
  // Extract archive (prefer Python zipfile for cross-platform path-with-spaces safety)
  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', zipPath, bundleDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', zipPath, bundleDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)

  const manifest = JSON.parse(readFileSync(join(bundleDir, 'manifest.json'), 'utf8'))
  assert(manifest.included_in_mooncakes === false, 'manifest must declare included_in_mooncakes=false')
  for (const [rel, expectedSha] of Object.entries(manifest.files_sha256)) {
    const p = join(bundleDir, rel)
    assert(existsSync(p), `missing bundled file: ${rel}`)
    const actualSha = createHash('sha256').update(readFileSync(p)).digest('hex')
    assert(actualSha === expectedSha, `SHA mismatch for ${rel}`)
  }

  const cliJs = join(bundleDir, 'cli.mjs')
  const uniJs = join(bundleDir, 'audit_unified.mjs')
  const run = (script, args, input) => {
    const r = spawnSync(process.execPath, [script, ...args], {cwd: cwdDir, input, encoding: 'utf8'})
    if (r.error) throw r.error
    let json = null
    try { json = JSON.parse((r.stdout || r.stderr).trim()) } catch {}
    return {status: r.status, json, combined: (r.stdout || '') + (r.stderr || '')}
  }

  // Copy synthetic fixtures into external cwd
  const tlGoodFile = join(cwdDir, 'good.jsonl')
  writeFileSync(tlGoodFile, readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))
  const tlBadFile = join(cwdDir, 'future.jsonl')
  writeFileSync(tlBadFile, readFileSync('examples/future_evidence.jsonl', 'utf8'))

  // 1. cli.mjs (provenance-strict + --stream + stdin + conflict exit 2 + missing file exit 2)
  const c1 = run(cliJs, ['--provenance-strict', tlGoodFile])
  assert(c1.status === 0 && c1.json?.verdict === 'GO', `bundled cli good failed: ${c1.status}`)
  const c2 = run(cliJs, ['--stream', '--provenance-strict', tlBadFile])
  assert(c2.status === 1 && c2.json?.verdict === 'HOLD', `bundled cli --stream future failed: ${c2.status}`)
  const c3 = run(cliJs, ['--stream', '-'], readFileSync(tlBadFile, 'utf8'))
  assert(c3.status === 0 && c3.json?.verdict === 'GO', `bundled cli --stream default stdin failed: ${c3.status}`)
  assert(run(cliJs, ['--stream', '--otlp', tlGoodFile]).status === 2, 'conflict must exit 2')
  assert(run(cliJs, [join(cwdDir, 'missing.jsonl')]).status === 2, 'missing file must exit 2')

  // 2. audit_unified.mjs: trajectlint + moon_trace + paired (clean GO & privacy HOLD) + openhands
  assert(run(uniJs, [tlGoodFile]).status === 0, 'unified trajectlint GO failed')

  const tr = JSON.parse(readFileSync('integration/moon_trace/fixtures/batch.jsonl', 'utf8').split(/\r?\n/)[0])
  tr.end_time_ms = tr.spans.span_1.end_time_ms
  tr.spans.span_1.input = 'clean'
  tr.spans.span_1.output = 'clean root output sufficiently long for audit checks.'
  tr.spans.span_2.input = 'clean'
  tr.spans.span_2.output = 'clean tool output sufficiently long for sidecar binding.'
  const sp2 = tr.spans.span_2
  const trFile = join(cwdDir, 'trace.json')
  const scFile = join(cwdDir, 'sidecar.json')
  writeFileSync(trFile, JSON.stringify(tr))
  writeFileSync(scFile, JSON.stringify({
    trace_id: tr.id,
    turns: [{role: 'assistant', turn_index: 1, timestamp: new Date(sp2.end_time_ms + 2000).toISOString(), citations: [{claim_id: 'c1', span_ids: [sp2.id], role: 'supporting'}]}],
    span_bindings: [{span_id: sp2.id, expected_tool_name: sp2.name, expected_end_time_ms: sp2.end_time_ms, delivered_at: new Date(sp2.end_time_ms + 1000).toISOString()}],
  }))
  const uPairGo = run(uniJs, ['--format', 'moon_trace', '--sidecar', scFile, trFile])
  assert(uPairGo.status === 0 && uPairGo.json?.publishable === true, `bundled unified paired GO failed: ${uPairGo.status} ${uPairGo.combined}`)

  const trDirty = structuredClone(tr)
  trDirty.spans.span_2.input = 'leak@audit.invalid'
  const uPairHold = run(uniJs, ['--format', 'moon_trace', '--sidecar', scFile, '-'], JSON.stringify(trDirty))
  assert(uPairHold.status === 1 && uPairHold.json?.verdict === 'HOLD' && !uPairHold.combined.includes('leak@audit.invalid'), 'bundled unified privacy+pair HOLD failed')

  const ohFile = join(cwdDir, 'oh.jsonl')
  writeFileSync(ohFile, JSON.stringify({trajectory: [{action: 'run', message: 'clean synthetic event', content: 'clean body', extras: {}}]}) + '\n')
  const uOh = run(uniJs, ['--format', 'openhands', ohFile])
  assert(uOh.status === 0 && uOh.json?.privacy_verdict === 'GO', `bundled unified openhands failed: ${uOh.status} ${uOh.combined}`)

  console.log(JSON.stringify({ok: true, bundle: manifest.bundle, files_verified: Object.keys(manifest.files_sha256).length, external_cwd_checks: 9}))
} finally {
  rmSync(bundleDir, {recursive: true, force: true})
  rmSync(cwdDir, {recursive: true, force: true})
}

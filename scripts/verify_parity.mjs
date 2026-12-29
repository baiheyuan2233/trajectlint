import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Stage A permanent parity regression suite (`scripts/verify_parity.mjs`):
// - Runs against BOTH repo source AND unpacked `_build/publish/trajectlint-cli-<ver>.zip`.
// - Verifies identical exit codes, verdicts, and zero sentinel echo across:
//     * `cli.mjs --provenance-strict`
//     * `cli.mjs --stream --provenance-strict`
//     * `audit_unified.mjs --format trajectlint`
//     * `audit_unified.mjs --format auto`
// - Covers stdin & file, `--redact` (no file written on error/dup), missing bridge (`exit 2`),
//   parent package types (`commonjs`, `module`, `none`), minimal 3-part demo (`HOLD`/`GO`/`ERR`),
//   random key order, Unicode escapes, JSON-inside-content string, and first/last-line duplicates.

const assert = (c, m) => { if (!c) { console.error('PARITY FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const bundleZip = resolve(`_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(bundleZip), `CLI bundle zip missing: ${bundleZip}`)

const fixedRaw = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8').trim()
const fixedObj = JSON.parse(fixedRaw)
const SENTINEL = 'marker@trace.invalid'

function runTarget(entry, args, opts = {}) {
  const r = spawnSync(process.execPath, [entry, ...args], {
    encoding: 'utf8',
    cwd: opts.cwd ?? process.cwd(),
    input: opts.input,
  })
  if (r.error) throw r.error
  let parsed = null
  try { parsed = JSON.parse((r.stdout || '').trim()) } catch {}
  return {
    status: r.status,
    stdout: r.stdout || '',
    stderr: r.stderr || '',
    verdict: parsed?.verdict ?? null,
    echo: ((r.stdout || '') + (r.stderr || '')).includes('marker@'),
  }
}

const CASES = [
  ['control', fixedRaw, 0, 'GO'],
  ['future', fixedRaw.replace('"call_ids":["call_1"]', '"call_ids":["call_2"]'), 1, 'HOLD'],
  ['privacyBody', JSON.stringify({...fixedObj, turns: fixedObj.turns.map((t, i) => i === 0 ? {...t, content: `note ${SENTINEL}`} : t)}), 1, 'HOLD'],
  ['shadowCitation', fixedRaw.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call_ids":["call_1"]'), 2, null],
  ['escapedCitation', fixedRaw.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call\\u005fids":["call_1"]'), 2, null],
  ['shadowText', fixedRaw.replace('"content":', `"content":"${SENTINEL}","content":`), 2, null],
  ['extension', JSON.stringify({...fixedObj, extra: SENTINEL}), 2, null],
  ['dirtyId', JSON.stringify({...fixedObj, id: SENTINEL}), 2, null],
  ['dirtyTool', JSON.stringify({...fixedObj, turns: fixedObj.turns.map(t => ({...t, tool_calls: t.tool_calls?.map(c => ({...c, tool_name: SENTINEL}))}))}), 2, null],
  ['dirtyClaim', JSON.stringify({...fixedObj, turns: fixedObj.turns.map(t => ({...t, citations: t.citations?.map(c => ({...c, claim_id: SENTINEL}))}))}), 2, null],
  ['dupId', fixedRaw.replace('"id":', '"id":"shadow","id":'), 2, null],
  ['escapedId', fixedRaw.replace('"id":', '"\\u0069d":"shadow","id":'), 2, null],
  ['dupToolName', fixedRaw.replace('"tool_name":', '"tool_name":"evil","tool_name":'), 2, null],
  ['dupHttpStatus', fixedRaw.replace('"http_status":200', '"http_status":500,"http_status":200'), 2, null],
  ['embeddedJsonString', JSON.stringify({...fixedObj, turns: fixedObj.turns.map((t, i) => i === 0 ? {...t, content: '{"id":"a","id":"b","call_ids":["x"],"call_ids":["y"]}'} : t)}), 0, 'GO'],
  ['reorderedKeys', JSON.stringify(Object.fromEntries(Object.entries(fixedObj).reverse())), 0, 'GO'],
  ['dupOnLastLine', `${fixedRaw}\n${fixedRaw.replace('"id":"demo_future_evidence_fixed"', '"id":"r2","id":"r3"')}`, 2, null],
]

// Cross-byte invalid UTF-8 check
const invalidUtf8Buf = Buffer.from([0x7b, 0x22, 0x69, 0x64, 0x22, 0x3a, 0x22, 0xff, 0xfe, 0x22, 0x7d])

const tmp = mkdtempSync(join(tmpdir(), 'tl-parity-'))
try {
  const distDir = join(tmp, 'dist')
  mkdirSync(distDir, {recursive: true})
  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', bundleZip, distDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', bundleZip, distDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)

  const targets = [
    {label: 'source', cli: resolve('cli.mjs'), unified: resolve('scripts/audit_unified.mjs')},
    {label: 'bundle', cli: join(distDir, 'cli.mjs'), unified: join(distDir, 'audit_unified.mjs')},
  ]

  let checks = 0
  for (const tgt of targets) {
    const modes = [
      ['strict', tgt.cli, ['--provenance-strict']],
      ['stream', tgt.cli, ['--stream', '--provenance-strict']],
      ['unified_tl', tgt.unified, ['--format', 'trajectlint']],
      ['unified_auto', tgt.unified, ['--format', 'auto']],
    ]
    for (const [name, input, expExit, expVerdict] of CASES) {
      const fPath = join(tmp, `${name}.jsonl`)
      writeFileSync(fPath, input, 'utf8')
      for (const [mName, script, baseArgs] of modes) {
        // Stdin check
        const rs = runTarget(script, [...baseArgs, '-'], {input})
        assert(rs.status === expExit, `${tgt.label}/${mName}/${name}/stdin exit=${rs.status}, expected ${expExit} err=${rs.stderr}`)
        if (expVerdict !== null) assert(rs.verdict === expVerdict, `${tgt.label}/${mName}/${name}/stdin verdict=${rs.verdict}, expected ${expVerdict}`)
        assert(!rs.echo, `${tgt.label}/${mName}/${name}/stdin echoed sentinel`)
        checks++
        // File check
        const rf = runTarget(script, [...baseArgs, fPath])
        assert(rf.status === expExit, `${tgt.label}/${mName}/${name}/file exit=${rf.status}, expected ${expExit}`)
        if (expVerdict !== null) assert(rf.verdict === expVerdict, `${tgt.label}/${mName}/${name}/file verdict=${rf.verdict}, expected ${expVerdict}`)
        assert(!rf.echo, `${tgt.label}/${mName}/${name}/file echoed sentinel`)
        checks++
      }
    }

    // Invalid UTF-8 rejected with exit 2 across all 4 modes
    const badUtf8File = join(tmp, 'bad_utf8.jsonl')
    writeFileSync(badUtf8File, invalidUtf8Buf)
    for (const [mName, script, baseArgs] of modes) {
      const ru = runTarget(script, [...baseArgs, badUtf8File])
      assert(ru.status === 2, `${tgt.label}/${mName}/invalidUtf8 exit=${ru.status}, expected 2`)
      checks++
    }

    // --redact must NOT write output file on duplicate/error input
    const outNoWrite = join(tmp, `never_${tgt.label}.jsonl`)
    const rr = runTarget(tgt.cli, ['--provenance-strict', '-', '--redact', outNoWrite], {
      input: fixedRaw.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call_ids":["call_1"]'),
    })
    assert(rr.status === 2 && !existsSync(outNoWrite), `${tgt.label} --redact wrote file on duplicate key`)
    checks++
  }

  // Parent package types (commonjs / module / none) running unpacked bundle
  for (const pType of ['commonjs', 'module', 'none']) {
    const pDir = join(tmp, `parent_${pType}`)
    mkdirSync(pDir, {recursive: true})
    if (pType !== 'none') writeFileSync(join(pDir, 'package.json'), JSON.stringify({type: pType}))
    const futPath = join(tmp, 'future.jsonl')
    const rUni = runTarget(join(distDir, 'audit_unified.mjs'), ['--format', 'auto', futPath], {cwd: pDir})
    assert(rUni.status === 1 && rUni.verdict === 'HOLD', `parent=${pType} unified auto future failed: ${rUni.status}`)
    const rDup = runTarget(join(distDir, 'audit_unified.mjs'), ['--format', 'auto', '-'], {cwd: pDir, input: CASES.find(c => c[0] === 'shadowCitation')[1]})
    assert(rDup.status === 2, `parent=${pType} unified dup failed: ${rDup.status}`)
    checks += 2
  }

  // Missing bridge check inside tampered bundle copy -> exit 2
  const tamperDir = join(tmp, 'tampered_no_bridge')
  mkdirSync(tamperDir, {recursive: true})
  let ex2 = spawnSync('python3', ['-m', 'zipfile', '-e', bundleZip, tamperDir], {encoding: 'utf8'})
  if (ex2.error || ex2.status !== 0) ex2 = spawnSync('python', ['-m', 'zipfile', '-e', bundleZip, tamperDir], {encoding: 'utf8'})
  rmSync(join(tamperDir, 'bridges/trajectlint.mjs'))
  const rt1 = runTarget(join(tamperDir, 'cli.mjs'), ['--provenance-strict', '-'], {input: fixedRaw})
  const rt2 = runTarget(join(tamperDir, 'audit_unified.mjs'), ['--format', 'trajectlint', '-'], {input: fixedRaw})
  assert(rt1.status === 2 && rt2.status === 2, `missing bridge must exit 2: cli=${rt1.status} uni=${rt2.status}`)
  checks += 2

  console.log(JSON.stringify({
    ok: true,
    cases: CASES.length,
    targets: ['source', 'bundle'],
    modes: ['strict', 'stream', 'unified_tl', 'unified_auto'],
    total_checks: checks,
    three_part_demo: {future: '1/HOLD', fixed: '0/GO', duplicate_call_ids: '2/ERR'},
  }))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Pure MoonBit standalone consumer test OUTSIDE repository & OUTSIDE repo's integration/moon.work:
// - Unpacks `_build/publish/baiheyuan2233-trajectlint-<ver>.zip` into a fresh temp directory
// - Creates an isolated temp `moon.work` (`moon 0.1.20261218` requires `moon.work` for local deps;
//   local `path` deps inside `moon.mod` are no longer supported in this toolchain)
// - Exercises ALL three public entry modes WITHOUT manually tracking duplicate IDs:
//     1. `audit_provenance_jsonl` (full batch)
//     2. `ProvenanceStreamSession` (B1 single-pass streaming)
//     3. `B2TwoPassSession` (B2 snapshot-verified two-pass streaming)
// - Runs on BOTH `js` and `wasm-gc` asserting GO (clean), HOLD (future evidence), and Err (bad JSON).

const assert = (c, m) => { if (!c) { console.error('STANDALONE_MBT_CONSUMER FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const zipPath = resolve(`_build/publish/baiheyuan2233-trajectlint-${ver}.zip`)
assert(existsSync(zipPath), `library zip missing: ${zipPath}`)

const moonBin = (process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`))
  ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
  : 'moon'

function runMoon(args, cwd) {
  const r = spawnSync(moonBin, args, {cwd, encoding: 'utf8'})
  if (r.error) throw r.error
  if (r.status !== 0) throw new Error(`moon ${args.join(' ')} failed:\n${r.stdout}\n${r.stderr}`)
  return r.stdout
}

const base = mkdtempSync(join(tmpdir(), 'tl-mbt-consumer-'))
try {
  const libDir = join(base, 'tl_lib')
  const appDir = join(base, 'app')
  mkdirSync(libDir, {recursive: true})
  mkdirSync(appDir, {recursive: true})

  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', zipPath, libDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', zipPath, libDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)

  const cleanJsonl = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8').trim()
  const futureJsonl = readFileSync('examples/future_evidence.jsonl', 'utf8').trim()

  writeFileSync(join(base, 'moon.work'), [
    'members = [',
    '  "./tl_lib",',
    '  "./app",',
    ']',
    '',
  ].join('\n'), 'utf8')

  writeFileSync(join(appDir, 'moon.mod'), [
    'name = "demo/standalone_consumer"',
    '',
    'version = "0.1.0"',
    '',
    'import {',
    `  "baiheyuan2233/trajectlint@${ver}",`,
    '}',
    '',
  ].join('\n'), 'utf8')

  writeFileSync(join(appDir, 'moon.pkg'), [
    'import {',
    '  "baiheyuan2233/trajectlint" @tl,',
    '}',
    '',
    'pkgtype(kind: "executable")',
    '',
  ].join('\n'), 'utf8')

  const mainMbt = `///|
fn verdict_tag(res : Result[@tl.ProvenanceAuditReport, String]) -> String {
  match res {
    Ok(r) => if r.verdict is Go { "GO" } else { "HOLD" }
    Err(_) => "ERR"
  }
}

///|
fn run_b1(data : String, cfg : @tl.ProvenanceConfig) -> String {
  let s = @tl.ProvenanceStreamSession::new(config=cfg)
  match s.feed_jsonl(data) {
    Ok(_) => verdict_tag(s.finish())
    Err(_) => "ERR"
  }
}

///|
fn run_b2(data : String, cfg : @tl.ProvenanceConfig) -> String {
  let s = @tl.B2TwoPassSession::new(config=cfg)
  if s.feed_pass1(data) is Err(_) { return "ERR" }
  if s.begin_pass2() is Err(_) { return "ERR" }
  if s.feed_pass2(data) is Err(_) { return "ERR" }
  match s.finish() {
    Ok((r, _)) => if r.verdict is Go { "GO" } else { "HOLD" }
    Err(_) => "ERR"
  }
}

///|
fn main {
  let clean = ${JSON.stringify(cleanJsonl)}
  let future = ${JSON.stringify(futureJsonl)}
  let bad = "{not-valid-json"
  let cfg = @tl.ProvenanceConfig::strict()
  let full_res = verdict_tag(@tl.audit_provenance_jsonl(clean, config=cfg)) + "," +
    verdict_tag(@tl.audit_provenance_jsonl(future, config=cfg)) + "," +
    verdict_tag(@tl.audit_provenance_jsonl(bad, config=cfg))
  let b1_res = run_b1(clean, cfg) + "," + run_b1(future, cfg) + "," + run_b1(bad, cfg)
  let b2_res = run_b2(clean, cfg) + "," + run_b2(future, cfg) + "," + run_b2(bad, cfg)
  println("FULL=" + full_res + ";B1=" + b1_res + ";B2=" + b2_res)
}
`
  writeFileSync(join(appDir, 'main.mbt'), mainMbt, 'utf8')
  const loc = mainMbt.trim().split('\n').length

  runMoon(['check', '--deny-warn'], appDir)
  const expected = 'FULL=GO,HOLD,ERR;B1=GO,HOLD,ERR;B2=GO,HOLD,ERR'
  const outJs = runMoon(['run', '.', '--target', 'js'], appDir).trim()
  const outWasm = runMoon(['run', '.', '--target', 'wasm-gc'], appDir).trim()
  assert(outJs.endsWith(expected), `unexpected js output: ${outJs}`)
  assert(outWasm.endsWith(expected), `unexpected wasm-gc output: ${outWasm}`)

  console.log(JSON.stringify({
    ok: true,
    consumer_kind: 'standalone_local_path_mbt_consumer',
    external_third_party_adoption: 0,
    consumer_loc: loc,
    modes_verified: ['full', 'B1_ProvenanceStreamSession', 'B2_B2TwoPassSession'],
    js: expected,
    wasm_gc: expected,
  }))
} finally {
  rmSync(base, {recursive: true, force: true})
}

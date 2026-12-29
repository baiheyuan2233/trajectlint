import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Pure MoonBit standalone consumer test OUTSIDE repository & OUTSIDE repo's integration/moon.work:
// - Unpacks `_build/publish/baiheyuan2233-trajectlint-<ver>.zip` into a fresh temp directory
// - Creates an isolated temp `moon.work` (`moon 0.1.20261218` requires `moon.work` for local deps)
// - Exercises ALL THREE STRICT PUBLISHABLE APIs WITHOUT manually tracking duplicate IDs:
//     1. `audit_publishable_jsonl` (full batch)
//     2. `ProvenanceStreamSession::new_publishable` (B1 single-pass streaming)
//     3. `B2TwoPassSession::new_publishable` (B2 snapshot-verified two-pass streaming)
// - Asserts exact CLI-parity contract across 9 cases (clean, body-email, future, dup-key,
//   email-id, email-ext, email-tool, email-claim, email-call) on BOTH `js` and `wasm-gc`,
//   plus ZERO raw sentinel echo.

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
  const row = JSON.parse(cleanJsonl)
  const mail = 'synthetic_review_marker@trace.invalid'
  const futureJsonl = readFileSync('examples/future_evidence.jsonl', 'utf8').trim()
  const bodyEmail = JSON.stringify({...row, turns: row.turns.map((t, i) => i === 0 ? {...t, content: mail} : t)})
  const dupKey = cleanJsonl.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call_ids":["call_1"]')
  const emailId = JSON.stringify({...row, id: mail})
  const emailExt = JSON.stringify({...row, extra: mail})
  const emailTool = JSON.stringify({...row, turns: row.turns.map(t => ({...t, tool_calls: t.tool_calls?.map(c => ({...c, tool_name: mail}))}))})
  const emailClaim = cleanJsonl.replace('claim_a_baseline', mail)
  const emailCall = cleanJsonl.replaceAll('call_1', mail)

  writeFileSync(join(base, 'moon.work'), 'members = [\n  "./tl_lib",\n  "./app",\n]\n', 'utf8')
  writeFileSync(join(appDir, 'moon.mod'), `name = "demo/standalone_consumer"\n\nversion = "0.1.0"\n\nimport {\n  "baiheyuan2233/trajectlint@${ver}",\n}\n`, 'utf8')
  writeFileSync(join(appDir, 'moon.pkg'), 'import {\n  "baiheyuan2233/trajectlint" @tl,\n}\n\npkgtype(kind: "executable")\n', 'utf8')

  const mainMbt = `///|
fn tag(res : Result[@tl.ProvenanceAuditReport, String], sentinel : String) -> String {
  match res {
    Ok(r) => {
      if @tl.render_provenance_json(r).contains(sentinel) { return "LEAK" }
      if r.verdict is Go { "GO" } else { "HOLD" }
    }
    Err(e) => if e.contains(sentinel) { "LEAK" } else { "ERR" }
  }
}

///|
fn run_b1(data : String, sentinel : String) -> String {
  let s = @tl.ProvenanceStreamSession::new_publishable()
  match s.feed_jsonl(data) {
    Ok(_) => tag(s.finish(), sentinel)
    Err(e) => if e.contains(sentinel) { "LEAK" } else { "ERR" }
  }
}

///|
fn run_b2(data : String, sentinel : String) -> String {
  let s = @tl.B2TwoPassSession::new_publishable()
  match s.feed_pass1(data) {
    Ok(_) => ()
    Err(e) => return if e.contains(sentinel) { "LEAK" } else { "ERR" }
  }
  match s.begin_pass2() {
    Ok(_) => ()
    Err(e) => return if e.contains(sentinel) { "LEAK" } else { "ERR" }
  }
  match s.feed_pass2(data) {
    Ok(_) => ()
    Err(e) => return if e.contains(sentinel) { "LEAK" } else { "ERR" }
  }
  match s.finish() {
    Ok((r, _)) => {
      if @tl.render_provenance_json(r).contains(sentinel) { "LEAK" }
      else if r.verdict is Go { "GO" } else { "HOLD" }
    }
    Err(e) => if e.contains(sentinel) { "LEAK" } else { "ERR" }
  }
}

///|
fn main {
  let m = ${JSON.stringify(mail)}
  let cases = [
    ${JSON.stringify(cleanJsonl)},
    ${JSON.stringify(bodyEmail)},
    ${JSON.stringify(futureJsonl)},
    ${JSON.stringify(dupKey)},
    ${JSON.stringify(emailId)},
    ${JSON.stringify(emailExt)},
    ${JSON.stringify(emailTool)},
    ${JSON.stringify(emailClaim)},
    ${JSON.stringify(emailCall)},
  ]
  let mut f_out = ""
  let mut b1_out = ""
  let mut b2_out = ""
  for i = 0; i < cases.length(); i = i + 1 {
    if i > 0 { f_out = f_out + ","; b1_out = b1_out + ","; b2_out = b2_out + "," }
    f_out = f_out + tag(@tl.audit_publishable_jsonl(cases[i]), m)
    b1_out = b1_out + run_b1(cases[i], m)
    b2_out = b2_out + run_b2(cases[i], m)
  }
  println("FULL=" + f_out + ";B1=" + b1_out + ";B2=" + b2_out)
}
`
  writeFileSync(join(appDir, 'main.mbt'), mainMbt, 'utf8')
  const loc = mainMbt.trim().split('\n').length

  runMoon(['check', '--deny-warn'], appDir)
  const seq = 'GO,HOLD,HOLD,ERR,ERR,ERR,ERR,ERR,ERR'
  const expected = `FULL=${seq};B1=${seq};B2=${seq}`
  const outJs = runMoon(['run', '.', '--target', 'js'], appDir).trim()
  const outWasm = runMoon(['run', '.', '--target', 'wasm-gc'], appDir).trim()
  assert(outJs.endsWith(expected), `unexpected js output: ${outJs}`)
  assert(outWasm.endsWith(expected), `unexpected wasm-gc output: ${outWasm}`)

  console.log(JSON.stringify({
    ok: true,
    consumer_kind: 'standalone_local_path_mbt_consumer',
    external_third_party_adoption: 0,
    consumer_loc: loc,
    cases_verified: 9,
    modes_verified: ['audit_publishable_jsonl', 'ProvenanceStreamSession::new_publishable', 'B2TwoPassSession::new_publishable'],
    js: expected,
    wasm_gc: expected,
  }))
} finally {
  rmSync(base, {recursive: true, force: true})
}

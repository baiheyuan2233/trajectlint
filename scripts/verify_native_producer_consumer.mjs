import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Standalone verification for `examples/native_producer_consumer/` outside the repo.
// Unpacks `_build/publish/baiheyuan2233-trajectlint-<ver>.zip`, creates an isolated
// temp `moon.work`, compiles & runs on BOTH `js` and `wasm-gc`, and asserts 6/6 scenarios
// pass across Full / B1 / B2 strict publishable APIs.
// Explicitly labeled self-built consumption (`independent_third_party_adoption: 0`).

const assert = (c, m) => { if (!c) { console.error('NATIVE_PRODUCER_CONSUMER FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const zipPath = resolve(`_build/publish/baiheyuan2233-trajectlint-${ver}.zip`)
assert(existsSync(zipPath), `library zip missing: ${zipPath}`)

const srcMain = resolve('examples/native_producer_consumer/main.mbt')
assert(existsSync(srcMain), `example source missing: ${srcMain}`)

const moonBin = (process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`))
  ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
  : 'moon'

function runMoon(args, cwd) {
  const r = spawnSync(moonBin, args, {cwd, encoding: 'utf8'})
  if (r.error) throw r.error
  if (r.status !== 0) throw new Error(`moon ${args.join(' ')} failed:\n${r.stdout}\n${r.stderr}`)
  return r.stdout
}

const base = mkdtempSync(join(tmpdir(), 'tl-native-pc-'))
try {
  const libDir = join(base, 'tl_lib')
  const appDir = join(base, 'app')
  mkdirSync(libDir, {recursive: true})
  mkdirSync(appDir, {recursive: true})

  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', zipPath, libDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', zipPath, libDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)

  writeFileSync(join(base, 'moon.work'), 'members = [\n  "./tl_lib",\n  "./app",\n]\n', 'utf8')
  writeFileSync(join(appDir, 'moon.mod'), `name = "demo/native_producer_consumer"\n\nversion = "0.1.0"\n\nimport {\n  "baiheyuan2233/trajectlint@${ver}",\n}\n`, 'utf8')
  writeFileSync(join(appDir, 'moon.pkg'), 'import {\n  "baiheyuan2233/trajectlint" @tl,\n}\n\npkgtype(kind: "executable")\n', 'utf8')
  writeFileSync(join(appDir, 'main.mbt'), readFileSync(srcMain, 'utf8'), 'utf8')

  const targets = ['js', 'wasm-gc']
  for (const target of targets) {
    const out = runMoon(['run', '--target', target, '.'], appDir)
    assert(out.includes('NATIVE_PRODUCER_CONSUMER_OK 10/10'), `${target} unexpected output:\n${out}`)
  }
  console.log(JSON.stringify({
    ok: true,
    scenarios_verified: 10,
    apis: ['audit_publishable_jsonl', 'ProvenanceStreamSession::new_publishable', 'B2TwoPassSession::new_publishable'],
    targets,
    archive: `_build/publish/baiheyuan2233-trajectlint-${ver}.zip`,
    isolated_moon_work: true,
    independent_third_party_adoption: 0,
  }))
} finally {
  rmSync(base, {recursive: true, force: true})
}

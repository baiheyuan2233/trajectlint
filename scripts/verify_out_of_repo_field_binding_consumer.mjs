// Out-of-repo consumer & registry-separation verifier for `verify_field_bindings*`.
// 1. Runs an isolated registry check BEFORE creating any `moon.work`: honestly
//    distinguishes missing symbol 4021 in published `0.2.0` from network/download
//    errors (NEVER classifies a download failure as a missing API).
// 2. Unpacks the freshly built candidate archive (`_build/publish/baiheyuan2233-trajectlint-<ver>.zip`)
//    into a temp directory strictly outside the repo, verifies `field_binding.mbt`
//    SHA-256 against `.files.json`, asserts zero `integration/` leakage, builds a
//    temporary `moon.work` linking `./lib` and `./client`, and verifies both
//    `--target js` and `--target wasm-gc` print `FIELD_BINDING_CONSUMER_OK`.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {cpSync, existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

const root = resolve(process.cwd())
const modText = readFileSync(join(root, 'moon.mod'), 'utf8')
const version = modText.match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const pkgName = (modText.match(/name\s*=\s*"([^"]+)"/)?.[1] ?? 'baiheyuan2233/trajectlint').replace('/', '-')
const zipPath = join(root, `_build/publish/${pkgName}-${version}.zip`)
const filesJsonPath = join(root, `_build/publish/${pkgName}-${version}.files.json`)
assert.ok(existsSync(zipPath), `Missing package archive: ${zipPath} (run node scripts/verify_package.mjs first)`)
assert.ok(existsSync(filesJsonPath), `Missing files manifest: ${filesJsonPath}`)

const manifest = JSON.parse(readFileSync(filesJsonPath, 'utf8'))
const expectedFbEntry = manifest.files.find(f => f.path === 'field_binding.mbt')
assert.ok(expectedFbEntry, 'files manifest missing field_binding.mbt')

const moonBin = (process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`))
  ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
  : 'moon'

function runMoon(args, cwd) {
  const res = spawnSync(moonBin, args, {cwd, encoding: 'utf8'})
  if (res.error) throw res.error
  return res
}

function unzipArchive(srcZip, destDir) {
  if (process.platform === 'win32') {
    const tar = spawnSync('tar', ['-xf', srcZip, '-C', destDir], {encoding: 'utf8'})
    if (!tar.error && tar.status === 0 && existsSync(join(destDir, 'moon.mod'))) return
  }
  const py = spawnSync('python3', ['-m', 'zipfile', '-e', srcZip, destDir], {encoding: 'utf8'})
  if (!py.error && py.status === 0 && existsSync(join(destDir, 'moon.mod'))) return
  const py2 = spawnSync('python', ['-m', 'zipfile', '-e', srcZip, destDir], {encoding: 'utf8'})
  if (!py2.error && py2.status === 0 && existsSync(join(destDir, 'moon.mod'))) return
  throw new Error(`Failed to extract ${srcZip}`)
}

const tmp = mkdtempSync(join(tmpdir(), 'tl-out-of-repo-fb-'))
try {
  const regDir = join(tmp, 'registry')
  const libDir = join(tmp, 'lib')
  const clientDir = join(tmp, 'client')
  const consumerSrc = join(root, 'integration/field_binding_consumer')
  const filter = src => !src.includes('_build') && !src.includes('.mooncakes')
  cpSync(consumerSrc, regDir, {recursive: true, filter})
  cpSync(consumerSrc, clientDir, {recursive: true, filter})

  // Step 1: Isolated registry check BEFORE creating moon.work
  const regCheck = runMoon(['check', '--target', 'js'], regDir)
  const regText = `${regCheck.stdout || ''}\n${regCheck.stderr || ''}`
  const resolvedVer = regText.match(/Using (?:cached )?baiheyuan2233\/trajectlint@([^\s]+)/)?.[1] ?? null
  let registryClass = 'unexpected_exit'
  if (regCheck.status === 0) {
    registryClass = 'compiled_with_symbol'
  } else if (/verify_field_bindings_json not found|\[4021\]/.test(regText)) {
    registryClass = 'missing_symbol_4021_in_published_version'
  } else if (/failed to download|connection|timeout|network|could not resolve|mooncakes\.io/i.test(regText)) {
    registryClass = 'registry_or_network_error'
  }

  // Step 2: Extract candidate archive outside repository (NO repo source access)
  assert.ok(!resolve(tmp).startsWith(root), 'Temp dir must be strictly outside repository root')
  unzipArchive(zipPath, libDir)
  const fbPath = join(libDir, 'field_binding.mbt')
  assert.ok(existsSync(fbPath), 'Unpacked archive missing field_binding.mbt')
  const fbSha = createHash('sha256').update(readFileSync(fbPath)).digest('hex')
  assert.equal(fbSha, expectedFbEntry.sha256, 'Unpacked field_binding.mbt SHA-256 mismatch')
  const topEntries = readdirSync(libDir)
  assert.ok(!topEntries.includes('integration'), 'Unpacked archive must not contain integration/')
  assert.ok(!topEntries.includes('scripts'), 'Unpacked archive must not contain scripts/')
  assert.ok(!topEntries.includes('moon.work'), 'Unpacked archive must not contain moon.work')

  writeFileSync(join(tmp, 'moon.work'), 'members = ["./lib", "./client"]\n', 'utf8')
  const chk = runMoon(['check', '--target', 'js', '--deny-warn'], clientDir)
  assert.equal(chk.status, 0, `Out-of-repo check failed:\n${chk.stdout}\n${chk.stderr}`)
  const runJs = runMoon(['run', '.', '--target', 'js'], clientDir)
  assert.equal(runJs.status, 0, `Out-of-repo JS run failed:\n${runJs.stdout}\n${runJs.stderr}`)
  assert.ok(runJs.stdout.includes('FIELD_BINDING_CONSUMER_OK'), 'JS output missing FIELD_BINDING_CONSUMER_OK')
  const runWasm = runMoon(['run', '.', '--target', 'wasm-gc'], clientDir)
  assert.equal(runWasm.status, 0, `Out-of-repo WasmGC run failed:\n${runWasm.stdout}\n${runWasm.stderr}`)
  assert.ok(runWasm.stdout.includes('FIELD_BINDING_CONSUMER_OK'), 'WasmGC output missing FIELD_BINDING_CONSUMER_OK')

  console.log(JSON.stringify({
    ok: true,
    consumer_kind: 'out_of_repo_unpacked_candidate_archive_check',
    independent_third_party_adoption: 0,
    archive: `_build/publish/${pkgName}-${version}.zip`,
    archive_field_binding_sha256: fbSha,
    outside_repo_verified: true,
    registry_check: {
      exit_code: regCheck.status,
      classification: registryClass,
      resolved_version: resolvedVer,
      missing_symbol_4021: registryClass === 'missing_symbol_4021_in_published_version',
    },
    candidate_targets_passed: ['js', 'wasm-gc'],
  }))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

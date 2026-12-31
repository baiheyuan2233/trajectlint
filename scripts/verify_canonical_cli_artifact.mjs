// Strict canonical CLI bundle artifact verifier (zero wildcards, exact version
// binding from root `moon.mod`, SHA-256 + inventory + unpacked smoke run).
//
// Modes:
//   --dir <path> --expected-version <semver>   Verify downloaded CI artifact dir
//   --self-test                                Verify 5 negative fault injections
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

const SEMVER_RE = /^\d+\.\d+\.\d+$/

function readRootVersion() {
  const text = readFileSync(resolve('moon.mod'), 'utf8')
  const m = text.match(/^version\s*=\s*"([^"]+)"/m)
  assert.ok(m, 'moon.mod missing version field')
  assert.match(m[1], SEMVER_RE, `Invalid semver in moon.mod: ${m[1]}`)
  return m[1]
}

function sha256File(filePath) {
  return createHash('sha256').update(readFileSync(filePath)).digest('hex')
}

function extractZip(zipPath, destDir) {
  if (process.platform === 'win32') {
    const tar = spawnSync('tar', ['-xf', zipPath, '-C', destDir], {encoding: 'utf8'})
    if (!tar.error && tar.status === 0 && existsSync(join(destDir, 'cli.mjs'))) return
  }
  const uz = spawnSync('unzip', ['-q', '-o', zipPath, '-d', destDir], {encoding: 'utf8'})
  if (!uz.error && uz.status === 0 && existsSync(join(destDir, 'cli.mjs'))) return
  for (const py of ['python3', 'python']) {
    const r = spawnSync(py, ['-m', 'zipfile', '-e', zipPath, destDir], {encoding: 'utf8'})
    if (!r.error && r.status === 0 && existsSync(join(destDir, 'cli.mjs'))) return
  }
  throw new Error(`Failed to extract ${zipPath}`)
}

function walkFiles(dir, prefix = '') {
  const out = []
  for (const ent of readdirSync(dir, {withFileTypes: true})) {
    const rel = prefix ? `${prefix}/${ent.name}` : ent.name
    if (ent.isDirectory()) out.push(...walkFiles(join(dir, ent.name), rel))
    else out.push(rel)
  }
  return out.sort()
}

function verifyCanonicalArtifactDir(dirPath, expectedVersion, runSmoke = true) {
  assert.match(expectedVersion, SEMVER_RE, `Invalid expected version: ${expectedVersion}`)
  const rootVer = readRootVersion()
  assert.equal(expectedVersion, rootVer, `Expected version ${expectedVersion} != moon.mod ${rootVer}`)
  assert.ok(existsSync(dirPath), `Canonical artifact directory missing: ${dirPath}`)

  const expZipName = `trajectlint-cli-${expectedVersion}.zip`
  const expJsonName = `trajectlint-cli-${expectedVersion}.files.json`
  const entries = readdirSync(dirPath).sort()
  assert.deepEqual(
    entries,
    [expJsonName, expZipName].sort(),
    `Expected EXACTLY [${expJsonName}, ${expZipName}] in ${dirPath}, got ${JSON.stringify(entries)}`,
  )

  const zipPath = join(dirPath, expZipName)
  const jsonPath = join(dirPath, expJsonName)
  const info = JSON.parse(readFileSync(jsonPath, 'utf8'))
  assert.equal(
    info.archive,
    `_build/publish/${expZipName}`,
    `Manifest archive mismatch: ${info.archive} != _build/publish/${expZipName}`,
  )
  assert.equal(info.file_count, info.files.length, `file_count (${info.file_count}) != files.length (${info.files.length})`)
  const actualZipSha = sha256File(zipPath)
  assert.equal(actualZipSha, info.zip_sha256, `zip SHA-256 mismatch: ${actualZipSha} != ${info.zip_sha256}`)

  const tmp = mkdtempSync(join(tmpdir(), 'tl-canon-verify-'))
  try {
    extractZip(zipPath, tmp)
    const actualFiles = walkFiles(tmp)
    const expectedFiles = info.files.map(f => f.path).sort()
    assert.deepEqual(actualFiles, expectedFiles, 'Unpacked zip inventory mismatch vs files.json')
    for (const row of info.files) {
      const h = sha256File(join(tmp, row.path))
      assert.equal(h, row.sha256, `Per-file SHA-256 mismatch for ${row.path}`)
    }
    const bundleManifest = JSON.parse(readFileSync(join(tmp, 'manifest.json'), 'utf8'))
    assert.equal(bundleManifest.version, expectedVersion, `bundle manifest.version (${bundleManifest.version}) != ${expectedVersion}`)
    assert.equal(bundleManifest.bundle, `trajectlint-cli-${expectedVersion}`, `bundle manifest.bundle mismatch: ${bundleManifest.bundle}`)

    if (runSmoke) {
      const r1 = spawnSync(process.execPath, [join(tmp, 'cli.mjs'), '--provenance-strict', join(tmp, 'examples/future_evidence.jsonl')], {cwd: tmp, encoding: 'utf8'})
      const r2 = spawnSync(process.execPath, [join(tmp, 'cli.mjs'), '--provenance-strict', join(tmp, 'examples/future_evidence_fixed.jsonl')], {cwd: tmp, encoding: 'utf8'})
      assert.equal(r1.status, 1, `Canonical future_evidence expected exit 1, got ${r1.status}`)
      assert.equal(r2.status, 0, `Canonical future_evidence_fixed expected exit 0, got ${r2.status}`)
    }
  } finally {
    rmSync(tmp, {recursive: true, force: true})
  }
  return {ok: true, version: expectedVersion, zip_name: expZipName, zip_sha256: actualZipSha, file_count: info.file_count}
}

function runSelfTest() {
  const ver = readRootVersion()
  const pubDir = resolve('_build/publish')
  const zipName = `trajectlint-cli-${ver}.zip`
  const jsonName = `trajectlint-cli-${ver}.files.json`
  assert.ok(existsSync(join(pubDir, zipName)), `Missing ${zipName}; run build_cli_bundle.mjs first`)
  assert.ok(existsSync(join(pubDir, jsonName)), `Missing ${jsonName}; run build_cli_bundle.mjs first`)

  const mkStage = () => {
    const d = mkdtempSync(join(tmpdir(), 'tl-canon-selftest-'))
    cpSync(join(pubDir, zipName), join(d, zipName))
    cpSync(join(pubDir, jsonName), join(d, jsonName))
    return d
  }

  // Positive control
  const okDir = mkStage()
  try {
    verifyCanonicalArtifactDir(okDir, ver, true)
  } finally {
    rmSync(okDir, {recursive: true, force: true})
  }

  let negPassed = 0
  const expectFail = (label, mutate) => {
    const d = mkStage()
    try {
      mutate(d)
      let rejected = false
      try {
        verifyCanonicalArtifactDir(d, ver, false)
      } catch {
        rejected = true
      }
      assert.ok(rejected, `Negative self-test FAILED to reject: ${label}`)
      negPassed++
    } finally {
      rmSync(d, {recursive: true, force: true})
    }
  }

  // 1. Mixed old-version artifact alongside current version
  expectFail('mixed_old_version', d => {
    writeFileSync(join(d, 'trajectlint-cli-0.2.0.zip'), 'stale')
  })
  // 2. Missing zip file
  expectFail('missing_zip', d => {
    rmSync(join(d, zipName))
  })
  // 3. Missing files.json manifest
  expectFail('missing_files_json', d => {
    rmSync(join(d, jsonName))
  })
  // 4. Wrong-version manifest referencing 0.2.0
  expectFail('wrong_version_manifest', d => {
    const p = join(d, jsonName)
    const info = JSON.parse(readFileSync(p, 'utf8'))
    info.archive = '_build/publish/trajectlint-cli-0.2.0.zip'
    writeFileSync(p, JSON.stringify(info, null, 2))
  })
  // 5. Tampered zip byte (SHA-256 mismatch)
  expectFail('tampered_zip_byte', d => {
    const p = join(d, zipName)
    const b = readFileSync(p)
    b[b.length - 1] ^= 0xff
    writeFileSync(p, b)
  })
  // 6. File-count mismatch
  expectFail('file_count_mismatch', d => {
    const p = join(d, jsonName)
    const info = JSON.parse(readFileSync(p, 'utf8'))
    info.file_count = info.files.length + 1
    writeFileSync(p, JSON.stringify(info, null, 2))
  })

  console.log(JSON.stringify({ok: true, self_test: true, version: ver, negative_checks_passed: negPassed}))
}

const args = process.argv.slice(2)
if (args.includes('--self-test')) {
  runSelfTest()
} else {
  const dIdx = args.indexOf('--dir')
  const vIdx = args.indexOf('--expected-version')
  assert.ok(dIdx >= 0 && args[dIdx + 1], 'Usage: --dir <path> --expected-version <semver> | --self-test')
  assert.ok(vIdx >= 0 && args[vIdx + 1], 'Usage: --dir <path> --expected-version <semver> | --self-test')
  const res = verifyCanonicalArtifactDir(resolve(args[dIdx + 1]), args[vIdx + 1], true)
  console.log(JSON.stringify(res))
}

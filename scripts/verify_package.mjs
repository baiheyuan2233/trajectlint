import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdtempSync, readdirSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Verifies Mooncakes package archive contents and standalone unpacked build/tests.
// Does NOT run `moon login` or `moon publish`.

const REQUIRED_PATHS = [
  'moon.mod',
  'LICENSE',
  'README.md',
  'trajectlint.mbt',
  'scanner.mbt',
  'auditor.mbt',
  'provenance.mbt',
  'wait_replay.mbt',
  'causal_graph.mbt',
  'causal_analysis.mbt',
  'root_cause.mbt',
  'dependency_slice.mbt',
  'minimizer.mbt',
  'recorder.mbt',
  'field_binding.mbt',
  'cmd/bridge/bridge.mbt',
  'cmd/main/main.mbt',
]

const FORBIDDEN_PREFIXES = [
  'integration/',
  'moon.work',
  'review/',
  'scripts/',
  'docs/',
  'cli.mjs',
  'cli.test.mjs',
  'evaluate.mjs',
  'AGENTS.md',
  'HACKATHON.md',
  '.git/',
]

function run(cmd, args, cwd) {
  const res = spawnSync(cmd, args, {cwd, encoding: 'utf8'})
  if (res.error && res.error.code === 'ENOENT' && process.platform === 'win32' && cmd === 'moon') {
    const res2 = spawnSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`, args, {cwd, encoding: 'utf8'})
    if (res2.error) throw res2.error
    if (res2.status !== 0) {
      throw new Error(`${cmd} ${args.join(' ')} failed (exit=${res2.status})\n${res2.stdout}\n${res2.stderr}`)
    }
    return `${res2.stdout || ''}\n${res2.stderr || ''}`
  }
  if (res.error) throw res.error
  if (res.status !== 0) {
    throw new Error(`${cmd} ${args.join(' ')} failed (exit=${res.status})\n${res.stdout}\n${res.stderr}`)
  }
  return `${res.stdout || ''}\n${res.stderr || ''}`
}

function unzipArchive(zipPath, destDir) {
  // 1. Prefer `tar -xf` (bsdtar on Windows 10+/Server 2022+ & macOS; handles zip reliably)
  if (process.platform === 'win32') {
    const tar = spawnSync('tar', ['-xf', zipPath, '-C', destDir], {encoding: 'utf8'})
    if (!tar.error && tar.status === 0 && existsSync(join(destDir, 'moon.mod'))) return
    const ps = spawnSync(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        `$ErrorActionPreference='Stop'; Expand-Archive -LiteralPath '${zipPath.replace(/'/g, "''")}' -DestinationPath '${destDir.replace(/'/g, "''")}' -Force`,
      ],
      {encoding: 'utf8'},
    )
    if (!ps.error && ps.status === 0 && existsSync(join(destDir, 'moon.mod'))) return
    throw new Error(`Failed to unpack ${zipPath}: tar=${tar.stderr || tar.status}, ps=${ps.stderr || ps.status}, entries=${readdirSync(destDir).join(',')}`)
  }
  const py = spawnSync('python3', ['-m', 'zipfile', '-e', zipPath, destDir], {encoding: 'utf8'})
  if (!py.error && py.status === 0 && existsSync(join(destDir, 'moon.mod'))) return
  run('unzip', ['-q', '-o', zipPath, '-d', destDir], process.cwd())
}

const listOut = run('moon', ['package', '--list'], process.cwd())
const rawLines = listOut.split(/\r?\n/).map(l => l.trim().replace(/\\/g, '/'))
const listedFiles = rawLines.filter(l => {
  if (!l) return false
  if (l.startsWith('Running moon')) return false
  if (l.startsWith('Finished.')) return false
  if (l === 'Check passed') return false
  if (l.startsWith('Package to ')) return false
  if (l.startsWith('Publishing')) return false
  if (l.startsWith('Files')) return false
  if (l.startsWith('Warning')) return false
  return true
})

const missingRequired = REQUIRED_PATHS.filter(p => !listedFiles.includes(p))
const forbiddenFound = listedFiles.filter(f =>
  FORBIDDEN_PREFIXES.some(pref => f === pref || f.startsWith(pref)),
)

if (missingRequired.length > 0 || forbiddenFound.length > 0) {
  console.error(JSON.stringify({ok: false, missingRequired, forbiddenFound, fileCount: listedFiles.length}, null, 2))
  process.exit(1)
}

run('moon', ['package'], process.cwd())
const modText = readFileSync('moon.mod', 'utf8')
const verMatch = modText.match(/version\s*=\s*"([^"]+)"/)
const nameMatch = modText.match(/name\s*=\s*"([^"]+)"/)
const version = verMatch ? verMatch[1] : '0.2.0'
const pkgName = (nameMatch ? nameMatch[1] : 'baiheyuan2233/trajectlint').replace('/', '-')
const zipPath = resolve(`_build/publish/${pkgName}-${version}.zip`)
if (!existsSync(zipPath)) {
  throw new Error(`Expected package archive not found: ${zipPath}`)
}
const zipBytes = readFileSync(zipPath)
const sha256 = createHash('sha256').update(zipBytes).digest('hex')

// Double-pack repeatability check: run `moon package` a second time and verify identical content hashes
const hashUnpackedArchive = zPath => {
  const d = mkdtempSync(join(tmpdir(), 'trajectlint pkg check-'))
  try {
    unzipArchive(zPath, d)
    const hashes = {}
    const mismatches = []
    const crlfFiles = []
    for (const rel of listedFiles) {
      const unpackedFile = join(d, rel)
      const srcFile = resolve(rel)
      if (!existsSync(unpackedFile) || !existsSync(srcFile)) {
        mismatches.push(rel)
        continue
      }
      const unpackedBytes = readFileSync(unpackedFile)
      const srcBytes = readFileSync(srcFile)
      if (unpackedBytes.includes(Buffer.from('\r\n'))) crlfFiles.push(rel)
      const hUnpacked = createHash('sha256').update(unpackedBytes).digest('hex')
      const hSrc = createHash('sha256').update(srcBytes).digest('hex')
      hashes[rel] = hUnpacked
      if (hUnpacked !== hSrc) mismatches.push(rel)
    }
    const contentSha = createHash('sha256')
      .update(JSON.stringify(Object.fromEntries(Object.entries(hashes).sort())))
      .digest('hex')
    return {d, contentSha, hashes, mismatches, crlfFiles}
  } catch (e) {
    rmSync(d, {recursive: true, force: true})
    throw e
  }
}

const firstCheck = hashUnpackedArchive(zipPath)
let mooncakesFilesJson = null
try {
  if (resolve(firstCheck.d).startsWith(resolve(process.cwd()))) {
    throw new Error(`Unpacked archive dir must be outside repo root: ${firstCheck.d}`)
  }
  const actualUnpackedFiles = []
  const walk = (dir, prefix = '') => {
    for (const ent of readdirSync(dir, {withFileTypes: true})) {
      const rel = prefix ? `${prefix}/${ent.name}` : ent.name
      if (ent.isDirectory()) walk(join(dir, ent.name), rel)
      else actualUnpackedFiles.push(rel)
    }
  }
  walk(firstCheck.d)
  const extraUnpacked = actualUnpackedFiles.filter(f => !listedFiles.includes(f))
  if (extraUnpacked.length > 0) {
    throw new Error(`Unexpected extra files inside unpacked archive: ${extraUnpacked.join(', ')}`)
  }
  if (firstCheck.mismatches.length > 0) {
    throw new Error(`Archive file SHA256 mismatch: ${firstCheck.mismatches.join(', ')}`)
  }
  if (firstCheck.crlfFiles.length > 0) {
    throw new Error(`Packaged files contain CRLF line endings (expected unified LF): ${firstCheck.crlfFiles.join(', ')}`)
  }
  // Emit sorted per-file inventory for cross-platform archive tracking
  const sortedEntries = Object.keys(firstCheck.hashes).sort().map(rel => {
    const b = readFileSync(join(firstCheck.d, rel))
    return {path: rel, size_bytes: b.length, sha256: firstCheck.hashes[rel]}
  })
  const gitSha = (spawnSync('git', ['rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'
  const moonVer = (spawnSync(process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`) ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe` : 'moon', ['version'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'
  const filesJsonPath = resolve(`_build/publish/${pkgName}-${version}.files.json`)
  const filesPayload = {
    archive: `_build/publish/${pkgName}-${version}.zip`,
    zip_size_bytes: zipBytes.length,
    zip_sha256: sha256,
    normalized_content_sha256: firstCheck.contentSha,
    build_source: {git_sha: gitSha, node_version: process.version, moon_version: moonVer, platform: process.platform, arch: process.arch},
    file_count: sortedEntries.length,
    files: sortedEntries,
  }
  mooncakesFilesJson = `_build/publish/${pkgName}-${version}.files.json`
  const {writeFileSync} = await import('node:fs')
  writeFileSync(filesJsonPath, JSON.stringify(filesPayload, null, 2) + '\n', 'utf8')
  // Standalone check & test outside any parent moon.work
  run('moon', ['check', '--deny-warn'], firstCheck.d)
  run('moon', ['test', '--target', 'wasm-gc'], firstCheck.d)
  run('moon', ['test', '--target', 'js'], firstCheck.d)
} finally {
  rmSync(firstCheck.d, {recursive: true, force: true})
}

// Re-pack once more and confirm identical canonical content hash
run('moon', ['package'], process.cwd())
const secondCheck = hashUnpackedArchive(zipPath)
try {
  if (secondCheck.contentSha !== firstCheck.contentSha) {
    throw new Error(`Non-repeatable package content hash: ${firstCheck.contentSha} != ${secondCheck.contentSha}`)
  }
  console.log(JSON.stringify({
    ok: true,
    archive: `_build/publish/${pkgName}-${version}.zip`,
    files_manifest: mooncakesFilesJson,
    size_bytes: zipBytes.length,
    sha256,
    canonical_content_sha256: firstCheck.contentSha,
    double_pack_repeatable: true,
    crlf_files_found: firstCheck.crlfFiles.length,
    file_count: listedFiles.length,
    file_hash_mismatches: firstCheck.mismatches.length,
    required_checked: REQUIRED_PATHS.length,
    forbidden_found: forbiddenFound.length,
    standalone_checks: ['moon check --deny-warn', 'moon test --target wasm-gc', 'moon test --target js'],
  }, null, 2))
} finally {
  rmSync(secondCheck.d, {recursive: true, force: true})
}

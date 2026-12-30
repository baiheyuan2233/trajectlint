import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdtempSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Account-free release rehearsal script.
// Default offline mode: runs `run_release_candidate.mjs`, `verify_native_producer_consumer.mjs`,
// verifies both release archive SHA-256 checksums, and outputs `registry_install: "not_run"`.
// Opt-in `--registry-smoke --version <ver>` mode (NEVER run automatically; maintainer-only after
// `moon publish`): creates a clean temp project with NO `moon.work` and runs `moon add`.
// NEVER executes `moon login` or `moon publish`.

const args = process.argv.slice(2)
let registrySmoke = false
let version = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
for (let i = 0; i < args.length; i++) {
  if (args[i] === '--registry-smoke') registrySmoke = true
  else if (args[i] === '--version' && args[i + 1]) version = args[++i]
  else {
    console.error(`unknown arg: ${args[i]}`)
    process.exit(2)
  }
}

function sha256(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex')
}

function runCmd(cmd, cmdArgs, cwd = '.') {
  const r = spawnSync(cmd, cmdArgs, {cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
  if (r.error) throw r.error
  if (r.status !== 0) {
    throw new Error(`${cmd} ${cmdArgs.join(' ')} failed (exit ${r.status}):\n${r.stdout}\n${r.stderr}`)
  }
  return r.stdout
}

if (registrySmoke) {
  // Post-publish opt-in smoke test (NO moon.work, clean registry install).
  const moonBin = (process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`))
    ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
    : 'moon'
  const base = mkdtempSync(join(tmpdir(), 'tl-registry-smoke-'))
  try {
    runCmd(moonBin, ['new', 'smoke_app'], base)
    const appDir = join(base, 'smoke_app')
    runCmd(moonBin, ['add', `baiheyuan2233/trajectlint@${version}`], appDir)
    runCmd(moonBin, ['check', '--deny-warn'], appDir)
    console.log(JSON.stringify({
      ok: true,
      mode: 'registry_smoke',
      package: `baiheyuan2233/trajectlint@${version}`,
      isolated_no_moon_work: true,
      registry_install: 'passed',
    }, null, 2))
  } finally {
    rmSync(base, {recursive: true, force: true})
  }
  process.exit(0)
}

// Default offline rehearsal (no account, no network publish, no moon login/publish).
runCmd(process.execPath, ['scripts/run_release_candidate.mjs'])

const manifestPath = resolve('_build/acceptance/real/acceptance-manifest.json')
if (!existsSync(manifestPath)) {
  throw new Error('missing acceptance manifest on disk after run_release_candidate.mjs')
}
const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'))
const headSha = (spawnSync('git', ['rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout ?? '').trim()
if (!manifest.run_id || typeof manifest.run_id !== 'string') {
  throw new Error('manifest missing run_id')
}
if (manifest.git_sha !== headSha) {
  throw new Error(`manifest git_sha mismatch: ${manifest.git_sha} != ${headSha}`)
}
if (manifest.summary?.release_eligible !== true || manifest.summary?.checks_ok !== true || manifest.summary?.archives_ok !== true) {
  throw new Error(`manifest not release_eligible: ${JSON.stringify(manifest.summary)}`)
}

const npcOut = runCmd(process.execPath, ['scripts/verify_native_producer_consumer.mjs'])
const npcJson = JSON.parse(npcOut.trim().split('\n').filter(Boolean).at(-1))

const libZip = resolve(`_build/publish/baiheyuan2233-trajectlint-${version}.zip`)
const cliZip = resolve(`_build/publish/trajectlint-cli-${version}.zip`)
if (!existsSync(libZip) || !existsSync(cliZip)) {
  throw new Error('missing release archives after run_release_candidate.mjs')
}
const libSha = sha256(libZip)
const cliSha = sha256(cliZip)
if (manifest.archives?.mooncakes_library_zip?.sha256 !== libSha) {
  throw new Error('manifest mooncakes_library_zip sha256 mismatch with disk archive')
}
if (manifest.archives?.standalone_cli_zip?.sha256 !== cliSha) {
  throw new Error('manifest standalone_cli_zip sha256 mismatch with disk archive')
}

const summary = {
  ok: Boolean(manifest.summary.release_eligible && npcJson.ok),
  mode: 'offline_rehearsal',
  package: `baiheyuan2233/trajectlint@${version}`,
  release_candidate: {
    run_id: manifest.run_id,
    overall_ok: manifest.summary.overall_ok,
    checks_ok: manifest.summary.checks_ok,
    archives_ok: manifest.summary.archives_ok,
    release_eligible: manifest.summary.release_eligible,
    git_sha: manifest.git_sha,
    summary: manifest.summary,
  },
  native_producer_consumer: npcJson,
  archives: {
    library: {
      path: `_build/publish/baiheyuan2233-trajectlint-${version}.zip`,
      size_bytes: readFileSync(libZip).length,
      sha256: libSha,
    },
    cli_bundle: {
      path: `_build/publish/trajectlint-cli-${version}.zip`,
      size_bytes: readFileSync(cliZip).length,
      sha256: cliSha,
    },
  },
  registry_install: 'not_run',
  note: 'Stopped strictly before moon login / moon publish. Run with --registry-smoke --version ' + version + ' only after maintainer publishes.',
}

console.log(JSON.stringify(summary, null, 2))
if (!summary.ok) process.exit(1)

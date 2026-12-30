import {spawnSync} from 'node:child_process'
import {existsSync} from 'node:fs'

// Single end-to-end release-candidate command (`scripts/run_release_candidate.mjs`).
// Works from a fresh empty clone with zero manual preparation:
//   1. Lightweight precheck (`moon check --deny-warn`, `moon fmt`, `git diff --exit-code -- '*.mbt'`)
//   2. Builds root JS debug/release bridges, moon_trace & openhands bridges, Mooncakes zip, CLI zip
//   3. Runs evidence-driven `generate_acceptance_manifest.mjs --run --strict --require-archives`
//      into `_build/acceptance/real/` (never touches `_build/acceptance/empty/` or docs/).

const moonBin = (process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`))
  ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
  : 'moon'

function run(cmd, args, cwd = process.cwd()) {
  const r = spawnSync(cmd, args, {cwd, stdio: 'inherit'})
  if (r.error) throw r.error
  if (r.status !== 0) process.exit(r.status ?? 1)
}

run(moonBin, ['check', '--deny-warn'])
run(moonBin, ['fmt'])
run('git', ['diff', '--exit-code', '--', '*.mbt'])
run(moonBin, ['build', '--target', 'js'])
run(moonBin, ['build', '--target', 'js', '--release'])
run(moonBin, ['build', '--target', 'js'], 'integration/moon_trace')
run(moonBin, ['build', '--target', 'js', '--release'], 'integration/moon_trace')
run(moonBin, ['build', '--target', 'js'], 'integration/openhands')
run(moonBin, ['build', '--target', 'js', '--release'], 'integration/openhands')
run(process.execPath, ['scripts/verify_package.mjs'])
run(process.execPath, ['scripts/build_cli_bundle.mjs'])
run(process.execPath, [
  'scripts/generate_acceptance_manifest.mjs',
  '--run', '--strict', '--require-archives',
  '--results-dir', '_build/acceptance/real/raw',
  '--out', '_build/acceptance/real/acceptance-manifest.json',
])

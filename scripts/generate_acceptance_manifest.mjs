import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, readFileSync, writeFileSync} from 'node:fs'
import {dirname, join, resolve} from 'node:path'

// Evidence-driven acceptance manifest generator (`scripts/generate_acceptance_manifest.mjs`).
// NEVER hardcodes passing counts or embeds a self-referencing commit SHA in git!
// - Reads version-controlled plan from `docs/acceptance-plan.json`.
// - Writes runtime evidence to `_build/acceptance/acceptance-manifest.json` (gitignored by default).
// - In aggregation mode (without `--run`), ANY missing raw result is recorded as `not_run`
//   and `overall_ok` is `false`. Corrupted, truncated, stale-SHA, or non-zero-exit results
//   are ALWAYS recorded as `failed`. NEVER coerces failures into passes.

function parseArgs(argv) {
  const opts = {
    plan: 'docs/acceptance-plan.json',
    resultsDir: '_build/acceptance/raw',
    out: '_build/acceptance/acceptance-manifest.json',
    run: false,
    strict: false,
    expectedSha: null,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--plan') opts.plan = argv[++i]
    else if (a === '--results-dir') opts.resultsDir = argv[++i]
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--expected-sha') opts.expectedSha = argv[++i]
    else if (a === '--run') opts.run = true
    else if (a === '--strict') opts.strict = true
    else throw new Error(`unknown flag: ${a}`)
  }
  return opts
}

function resolveBin(cmd) {
  if (cmd === 'moon' && process.platform === 'win32') {
    const p = `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
    if (existsSync(p)) return p
  }
  if (cmd === 'node') return process.execPath
  return cmd
}

function parseSuiteCounts(parser, stdout) {
  const text = (stdout || '').trim()
  if (!text) return {ok: false, reason: 'empty_output', counts: null}
  if (parser === 'moon_test') {
    const m = text.match(/Total tests:\s*(\d+),\s*passed:\s*(\d+),\s*failed:\s*(\d+)/)
    if (!m) return {ok: false, reason: 'missing_moon_test_summary', counts: null}
    const total = Number(m[1]), passed = Number(m[2]), failed = Number(m[3])
    return {ok: total > 0 && passed === total && failed === 0, reason: failed > 0 ? 'failed_tests' : null, counts: {total, passed, failed}}
  }
  if (parser === 'node_test') {
    const mp = text.match(/ℹ pass (\d+)/)
    const mf = text.match(/ℹ fail (\d+)/)
    if (!mp || !mf) return {ok: false, reason: 'missing_node_test_summary', counts: null}
    const passed = Number(mp[1]), failed = Number(mf[1])
    return {ok: passed > 0 && failed === 0, reason: failed > 0 ? 'failed_tests' : null, counts: {total: passed + failed, passed, failed}}
  }
  if (parser === 'json_ok_last_line') {
    const lines = text.split(/\r?\n/).filter(l => l.trim().length > 0)
    // Walk backwards from end to find JSON object emitted at end
    for (let i = lines.length - 1; i >= 0; i--) {
      const line = lines[i].trim()
      if (!line.startsWith('{')) continue
      try {
        const obj = JSON.parse(line)
        if (typeof obj.ok !== 'boolean') return {ok: false, reason: 'missing_ok_boolean', counts: null}
        return {ok: obj.ok === true, reason: obj.ok ? null : 'ok_false', counts: obj}
      } catch {
        return {ok: false, reason: 'truncated_or_invalid_json', counts: null}
      }
    }
    return {ok: false, reason: 'missing_json_result', counts: null}
  }
  return {ok: false, reason: `unknown_parser:${parser}`, counts: null}
}

function sha256IfExists(relPath) {
  if (!existsSync(relPath)) return null
  const buf = readFileSync(relPath)
  return {size_bytes: buf.length, sha256: createHash('sha256').update(buf).digest('hex')}
}

const opts = parseArgs(process.argv.slice(2))
const plan = JSON.parse(readFileSync(opts.plan, 'utf8'))
const gitSha = opts.expectedSha || ((spawnSync('git', ['rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown')
const gitDirty = ((spawnSync('git', ['status', '--porcelain'], {encoding: 'utf8'}).stdout ?? '').trim().length > 0)
const moonVer = (spawnSync(resolveBin('moon'), ['version'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'

mkdirSync(opts.resultsDir, {recursive: true})

if (opts.run) {
  for (const suite of plan.required_suites) {
    const bin = resolveBin(suite.cmd[0])
    const args = suite.cmd.slice(1)
    const cwd = suite.cwd ? resolve(suite.cwd) : process.cwd()
    const t0 = Date.now()
    const res = spawnSync(bin, args, {cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
    const durationMs = Date.now() - t0
    const parsed = parseSuiteCounts(suite.parser, res.stdout)
    const record = {
      id: suite.id,
      git_sha: gitSha,
      git_dirty: gitDirty,
      command: suite.cmd.join(' '),
      cwd: suite.cwd ?? '.',
      exit_code: res.status ?? -1,
      duration_ms: durationMs,
      parser: suite.parser,
      parsed_ok: parsed.ok,
      parse_reason: parsed.reason,
      counts: parsed.counts,
      declared_exceptions: suite.declared_exceptions ?? [],
    }
    writeFileSync(join(opts.resultsDir, `${suite.id}.json`), JSON.stringify(record, null, 2) + '\n', 'utf8')
  }
}

const suitesOut = []
let passedCount = 0, failedCount = 0, notRunCount = 0, exceptionCount = 0

for (const suite of plan.required_suites) {
  const rf = join(opts.resultsDir, `${suite.id}.json`)
  if (!existsSync(rf)) {
    notRunCount++
    suitesOut.push({id: suite.id, status: 'not_run', reason: 'missing_result_file'})
    continue
  }
  let rec
  try {
    rec = JSON.parse(readFileSync(rf, 'utf8'))
  } catch {
    failedCount++
    suitesOut.push({id: suite.id, status: 'failed', reason: 'corrupt_or_truncated_result_json'})
    continue
  }
  if (typeof rec.exit_code !== 'number' || typeof rec.parsed_ok !== 'boolean' || typeof rec.git_sha !== 'string') {
    failedCount++
    suitesOut.push({id: suite.id, status: 'failed', reason: 'incomplete_result_schema'})
    continue
  }
  if (rec.git_sha !== gitSha) {
    failedCount++
    suitesOut.push({id: suite.id, status: 'failed', reason: 'stale_git_sha', recorded_sha: rec.git_sha, expected_sha: gitSha})
    continue
  }
  if (rec.exit_code !== 0 || rec.parsed_ok !== true) {
    failedCount++
    suitesOut.push({
      id: suite.id,
      status: 'failed',
      reason: rec.exit_code !== 0 ? `exit_${rec.exit_code}` : (rec.parse_reason || 'parsed_ok_false'),
      exit_code: rec.exit_code,
      counts: rec.counts ?? null,
    })
    continue
  }
  if (Array.isArray(suite.declared_exceptions) && suite.declared_exceptions.length > 0) {
    exceptionCount++
    suitesOut.push({
      id: suite.id,
      status: 'declared_exception',
      exit_code: 0,
      command: rec.command,
      counts: rec.counts ?? null,
      declared_exceptions: suite.declared_exceptions,
    })
  } else {
    passedCount++
    suitesOut.push({
      id: suite.id,
      status: 'passed',
      exit_code: 0,
      command: rec.command,
      counts: rec.counts ?? null,
    })
  }
}

const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const overallOk = failedCount === 0 && notRunCount === 0 && (passedCount + exceptionCount === plan.required_suites.length)

const manifest = {
  schema_version: '2.0',
  kind: 'runtime_acceptance_evidence',
  package: plan.package,
  git_sha: gitSha,
  git_dirty: gitDirty,
  toolchain: {moon: moonVer, node: process.version, os: `${process.platform}-${process.arch}`},
  archives: {
    mooncakes_library_zip: sha256IfExists(`_build/publish/baiheyuan2233-trajectlint-${ver}.zip`),
    standalone_cli_zip: sha256IfExists(`_build/publish/trajectlint-cli-${ver}.zip`),
  },
  summary: {
    required: plan.required_suites.length,
    passed: passedCount,
    declared_exception: exceptionCount,
    failed: failedCount,
    not_run: notRunCount,
    overall_ok: overallOk,
  },
  suites: suitesOut,
  declared_exceptions: plan.declared_exceptions,
  duplicate_key_coverage_matrix: plan.duplicate_key_coverage_matrix,
  external_or_manual_backlog: plan.external_or_manual_backlog,
}

mkdirSync(dirname(opts.out), {recursive: true})
writeFileSync(opts.out, JSON.stringify(manifest, null, 2) + '\n', 'utf8')
console.log(JSON.stringify({ok: overallOk, out: opts.out, summary: manifest.summary}))
if (opts.strict && !overallOk) process.exit(1)

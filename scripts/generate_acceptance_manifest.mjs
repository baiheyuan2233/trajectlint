import {spawnSync} from 'node:child_process'
import {createHash, randomBytes} from 'node:crypto'
import {existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync} from 'node:fs'
import {dirname, join, resolve} from 'node:path'

// Tamper-proof evidence-driven acceptance manifest generator (`scripts/generate_acceptance_manifest.mjs`).
// - Binds every raw suite JSON to: id, cmd_args, command, cwd, parser, plan_sha256, run_id,
//   actual git HEAD, git_dirty (before & after), toolchain (moon/node/platform/arch), archive SHA-256s.
// - `--expected-sha` ONLY asserts actual HEAD (never overrides collected HEAD).
// - `--synthetic-test-sha` is strictly for unit tests and marks `synthetic_test_mode: true, release_eligible: false`.
// - Re-validates counts independently from `parsed_ok`/`counts.ok` during aggregation.
// - Distinguishes `checks_ok` vs `release_eligible` (dirty tree or archive mismatch blocks release_eligible).
// - Never uploads raw third-party text or arbitrary stdout.

function parseArgs(argv) {
  const opts = {
    plan: 'docs/acceptance-plan.json',
    resultsDir: '_build/acceptance/real/raw',
    out: '_build/acceptance/real/acceptance-manifest.json',
    run: false,
    strict: false,
    allowDirty: false,
    requireArchives: false,
    offlineVerify: false,
    expectedSha: null,
    syntheticTestSha: null,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--plan') opts.plan = argv[++i]
    else if (a === '--results-dir') opts.resultsDir = argv[++i]
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--expected-sha') opts.expectedSha = argv[++i]
    else if (a === '--synthetic-test-sha') opts.syntheticTestSha = argv[++i]
    else if (a === '--run') opts.run = true
    else if (a === '--strict') opts.strict = true
    else if (a === '--allow-dirty') opts.allowDirty = true
    else if (a === '--require-archives') opts.requireArchives = true
    else if (a === '--offline-verify') opts.offlineVerify = true
    else throw new Error(`unknown flag: ${a}`)
  }
  return opts
}

function canonicalSort(v) {
  if (Array.isArray(v)) return v.map(canonicalSort)
  if (v && typeof v === 'object') {
    return Object.fromEntries(Object.keys(v).sort().map(k => [k, canonicalSort(v[k])]))
  }
  return v
}

function computePlanSha(plan) {
  return createHash('sha256').update(JSON.stringify(canonicalSort(plan)), 'utf8').digest('hex')
}

function validatePlan(plan) {
  if (!plan || typeof plan !== 'object') throw new Error('plan must be an object')
  if (typeof plan.schema_version !== 'string' || !plan.schema_version.trim()) {
    throw new Error('plan missing schema_version')
  }
  if (!Array.isArray(plan.required_suites) || plan.required_suites.length === 0) {
    throw new Error('plan required_suites must be a non-empty array')
  }
  const seen = new Set()
  for (const s of plan.required_suites) {
    if (!s.id || typeof s.id !== 'string') throw new Error('suite missing id')
    if (seen.has(s.id)) throw new Error(`duplicate suite id in plan: ${s.id}`)
    seen.add(s.id)
    if (!Array.isArray(s.cmd) || s.cmd.length === 0) throw new Error(`suite ${s.id} missing cmd array`)
    if (!s.parser || typeof s.parser !== 'string') throw new Error(`suite ${s.id} missing parser`)
  }
}

function resolveBin(cmd) {
  if (cmd === 'moon' && process.platform === 'win32') {
    const p = `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
    if (existsSync(p)) return p
  }
  if (cmd === 'node') return process.execPath
  return cmd
}

function sha256IfExists(relPath) {
  if (!existsSync(relPath)) return null
  const buf = readFileSync(relPath)
  return {size_bytes: buf.length, sha256: createHash('sha256').update(buf).digest('hex')}
}

function collectArchives(ver) {
  return {
    mooncakes_library_zip: sha256IfExists(`_build/publish/baiheyuan2233-trajectlint-${ver}.zip`),
    standalone_cli_zip: sha256IfExists(`_build/publish/trajectlint-cli-${ver}.zip`),
  }
}

function arraysEqual(a, b) {
  return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((v, i) => v === b[i])
}

function parseSuiteOutput(parser, stdout) {
  const text = (stdout || '').trim()
  if (!text) return {ok: false, reason: 'empty_output', counts: null, observedExceptions: []}
  if (parser === 'moon_test') {
    const m = text.match(/Total tests:\s*(\d+),\s*passed:\s*(\d+),\s*failed:\s*(\d+)/)
    if (!m) return {ok: false, reason: 'missing_moon_test_summary', counts: null, observedExceptions: []}
    const total = Number(m[1]), passed = Number(m[2]), failed = Number(m[3])
    const ok = total > 0 && passed + failed === total && failed === 0
    return {ok, reason: ok ? null : 'moon_test_count_mismatch', counts: {total, passed, failed}, observedExceptions: []}
  }
  if (parser === 'node_test') {
    const mp = text.match(/ℹ pass (\d+)/)
    const mf = text.match(/ℹ fail (\d+)/)
    const ms = text.match(/ℹ skipped (\d+)/)
    const mc = text.match(/ℹ cancelled (\d+)/)
    if (!mp || !mf || !ms || !mc) {
      return {ok: false, reason: 'missing_node_test_counter', counts: null, observedExceptions: []}
    }
    const passed = Number(mp[1]), failed = Number(mf[1]), skipped = Number(ms[1]), cancelled = Number(mc[1])
    const ok = passed > 0 && failed === 0 && skipped === 0 && cancelled === 0
    return {ok, reason: ok ? null : 'node_test_failure_or_skip', counts: {passed, failed, skipped, cancelled}, observedExceptions: []}
  }
  if (parser === 'verify_external') {
    const lines = text.split(/\r?\n/).filter(l => l.trim().length > 0)
    let reviewRows = 0, residual = 0, echo = 0, unexpectedFails = 0
    const observedExceptions = []
    for (const line of lines) {
      const m = line.match(/^\[(PASS|FAIL)\]\s+(review\/\S+)\s+(\{.*\})$/)
      if (!m) continue
      let det
      try { det = JSON.parse(m[3]) } catch { return {ok: false, reason: 'corrupt_review_line_json', counts: null, observedExceptions: []} }
      if (typeof det.total === 'number') reviewRows += det.total
      if (typeof det.residualCount === 'number') residual += det.residualCount
      if (typeof det.echoCount === 'number') echo += det.echoCount
      if (Array.isArray(det.unexpectedFails)) unexpectedFails += det.unexpectedFails.length
      if (Array.isArray(det.declaredExceptions)) {
        for (const ex of det.declaredExceptions) observedExceptions.push(String(ex))
      }
    }
    let tail = null
    for (let i = lines.length - 1; i >= 0; i--) {
      if (lines[i].trim().startsWith('{')) {
        try { tail = JSON.parse(lines[i].trim()) } catch { return {ok: false, reason: 'truncated_or_invalid_json', counts: null, observedExceptions} }
        break
      }
    }
    if (!tail || typeof tail.ok !== 'boolean' || typeof tail.total_checks !== 'number' || typeof tail.failed_checks !== 'number') {
      return {ok: false, reason: 'missing_verify_external_summary', counts: null, observedExceptions}
    }
    const counts = {
      ok: tail.ok,
      total_checks: tail.total_checks,
      failed_checks: tail.failed_checks,
      review_rows: reviewRows,
      residual_count: residual,
      echo_count: echo,
      unexpected_fails: unexpectedFails,
    }
    const ok = tail.ok === true && tail.failed_checks === 0 && residual === 0 && echo === 0 && unexpectedFails === 0
    return {ok, reason: ok ? null : 'verify_external_failed', counts, observedExceptions: [...new Set(observedExceptions)].sort()}
  }
  if (parser === 'json_ok_last_line') {
    const lines = text.split(/\r?\n/).filter(l => l.trim().length > 0)
    for (let i = lines.length - 1; i >= 0; i--) {
      const line = lines[i].trim()
      if (!line.startsWith('{')) continue
      try {
        const obj = JSON.parse(line)
        if (typeof obj.ok !== 'boolean') return {ok: false, reason: 'missing_ok_boolean', counts: null, observedExceptions: []}
        return {ok: obj.ok === true, reason: obj.ok ? null : 'ok_false', counts: obj, observedExceptions: []}
      } catch {
        return {ok: false, reason: 'truncated_or_invalid_json', counts: null, observedExceptions: []}
      }
    }
    return {ok: false, reason: 'missing_json_result', counts: null, observedExceptions: []}
  }
  return {ok: false, reason: `unknown_parser:${parser}`, counts: null, observedExceptions: []}
}

function isNonnegSafeInt(v) {
  return typeof v === 'number' && Number.isSafeInteger(v) && v >= 0
}
function isPosSafeInt(v) {
  return typeof v === 'number' && Number.isSafeInteger(v) && v > 0
}
function getNested(obj, dotPath) {
  let cur = obj
  for (const part of dotPath.split('.')) {
    if (cur === null || cur === undefined || typeof cur !== 'object' || !(part in cur)) return undefined
    cur = cur[part]
  }
  return cur
}

function validateCountsAgainstPlan(suite, rec) {
  const c = rec.counts
  if (!c || typeof c !== 'object') return {ok: false, reason: 'missing_counts'}
  const rules = suite.required_counts ?? {}
  if (suite.parser === 'moon_test') {
    if (!isNonnegSafeInt(c.total) || !isNonnegSafeInt(c.passed) || !isNonnegSafeInt(c.failed)) {
      return {ok: false, reason: 'invalid_moon_test_counts'}
    }
    if (c.total <= 0 || c.total < (rules.min_total ?? 1)) return {ok: false, reason: 'moon_test_total_below_min'}
    if (c.passed + c.failed !== c.total) return {ok: false, reason: 'moon_test_sum_mismatch'}
    if (c.failed !== 0 || c.passed !== c.total) return {ok: false, reason: 'moon_test_has_failures'}
    return {ok: true, isException: false}
  }
  if (suite.parser === 'node_test') {
    for (const k of ['passed', 'failed', 'skipped', 'cancelled']) {
      if (!isNonnegSafeInt(c[k])) return {ok: false, reason: `missing_or_invalid_node_counter:${k}`}
    }
    if (c.passed < (rules.min_passed ?? 1)) return {ok: false, reason: 'node_test_passed_below_min'}
    if (c.failed !== 0) return {ok: false, reason: 'node_test_has_failures'}
    if (c.skipped > (rules.max_skipped ?? 0)) return {ok: false, reason: 'node_test_has_skipped'}
    if (c.cancelled > (rules.max_cancelled ?? 0)) return {ok: false, reason: 'node_test_has_cancelled'}
    return {ok: true, isException: false}
  }
  if (suite.parser === 'verify_external') {
    for (const k of ['total_checks', 'failed_checks', 'review_rows', 'residual_count', 'echo_count', 'unexpected_fails']) {
      if (!isNonnegSafeInt(c[k])) return {ok: false, reason: `missing_or_invalid_verify_external_field:${k}`}
    }
    if (c.ok !== true) return {ok: false, reason: 'verify_external_ok_false'}
    if (c.total_checks < (rules.min_total_checks ?? 1)) return {ok: false, reason: 'verify_external_checks_below_min'}
    if (c.failed_checks > (rules.max_failed_checks ?? 0)) return {ok: false, reason: 'verify_external_failed_checks'}
    if (c.review_rows < (rules.min_review_rows ?? 1)) return {ok: false, reason: 'verify_external_review_rows_below_min'}
    if (c.residual_count > (rules.max_residual ?? 0)) return {ok: false, reason: 'verify_external_residual_detected'}
    if (c.echo_count > (rules.max_echo ?? 0)) return {ok: false, reason: 'verify_external_echo_detected'}
    if (c.unexpected_fails !== 0) return {ok: false, reason: 'verify_external_unexpected_fails'}
    const allowed = new Set(rules.allowed_exceptions ?? suite.declared_exceptions ?? [])
    const observed = Array.isArray(rec.observed_exceptions) ? rec.observed_exceptions : []
    for (const ex of observed) {
      if (!allowed.has(ex)) return {ok: false, reason: `undeclared_exception:${ex}`}
    }
    return {ok: true, isException: observed.length > 0}
  }
  if (suite.parser === 'json_ok_last_line') {
    if (c.ok !== true) return {ok: false, reason: 'json_ok_false'}
    if (rules.min_fields) {
      for (const [k, minV] of Object.entries(rules.min_fields)) {
        if (!isNonnegSafeInt(c[k]) || c[k] < minV) {
          return {ok: false, reason: `missing_or_low_count:${k}`}
        }
      }
    }
    if (rules.exact_fields) {
      for (const [k, expV] of Object.entries(rules.exact_fields)) {
        if (typeof expV === 'number' && !isNonnegSafeInt(c[k])) {
          return {ok: false, reason: `invalid_int_field:${k}`}
        }
        if (c[k] !== expV) {
          return {ok: false, reason: `count_mismatch:${k}`}
        }
      }
    }
    if (rules.exact_nested) {
      for (const [dotPath, expV] of Object.entries(rules.exact_nested)) {
        const got = getNested(c, dotPath)
        if (typeof expV === 'number' && !isNonnegSafeInt(got)) {
          return {ok: false, reason: `invalid_nested_int:${dotPath}`}
        }
        if (got !== expV) {
          return {ok: false, reason: `nested_mismatch:${dotPath}`}
        }
      }
    }
    if (rules.worker_product_check) {
      const {cases_per_round, modes} = rules.worker_product_check
      if (!isPosSafeInt(c.workers) || !isPosSafeInt(c.rounds_per_worker) || !isPosSafeInt(c.checks)) {
        return {ok: false, reason: 'invalid_worker_dimensions'}
      }
      if (c.checks !== c.workers * c.rounds_per_worker * cases_per_round * modes) {
        return {ok: false, reason: 'worker_product_mismatch'}
      }
    }
    return {ok: true, isException: false}
  }
  return {ok: false, reason: `unknown_parser:${suite.parser}`}
}

const opts = parseArgs(process.argv.slice(2))
const plan = JSON.parse(readFileSync(opts.plan, 'utf8'))
validatePlan(plan)
const planSha = computePlanSha(plan)
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'

const actualHead = ((spawnSync('git', ['rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown')
if (opts.expectedSha && opts.expectedSha !== actualHead) {
  console.error(JSON.stringify({ok: false, error: 'expected_sha_mismatch', expected: opts.expectedSha, actual_head: actualHead}))
  process.exit(1)
}
const syntheticTestMode = Boolean(opts.syntheticTestSha)
const effectiveSha = syntheticTestMode ? opts.syntheticTestSha : actualHead
const gitDirtyBefore = ((spawnSync('git', ['status', '--porcelain'], {encoding: 'utf8'}).stdout ?? '').trim().length > 0)
const moonVer = (spawnSync(resolveBin('moon'), ['version'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'
const archives = collectArchives(ver)

function atomicWriteJson(outPath, obj) {
  const dir = dirname(outPath)
  mkdirSync(dir, {recursive: true})
  const tmpPath = `${outPath}.tmp-${process.pid}-${randomBytes(4).toString('hex')}`
  try {
    writeFileSync(tmpPath, JSON.stringify(obj, null, 2) + '\n', 'utf8')
    renameSync(tmpPath, outPath)
  } catch (e) {
    if (existsSync(tmpPath)) rmSync(tmpPath, {force: true})
    throw e
  }
}

if (opts.run) {
  const runId = `${Date.now()}-${randomBytes(6).toString('hex')}`
  const targetDir = resolve(opts.resultsDir)
  mkdirSync(dirname(targetDir), {recursive: true})
  const stageDir = `${targetDir}.tmp-${runId}`
  mkdirSync(stageDir, {recursive: true})
  try {
    for (const suite of plan.required_suites) {
      const bin = resolveBin(suite.cmd[0])
      const args = suite.cmd.slice(1)
      const cwdRel = suite.cwd ?? '.'
      const cwd = resolve(cwdRel)
      const t0 = Date.now()
      const res = spawnSync(bin, args, {cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
      const durationMs = Date.now() - t0
      const parsed = parseSuiteOutput(suite.parser, res.stdout)
      const record = {
        schema_version: plan.schema_version,
        id: suite.id,
        plan_sha256: planSha,
        run_id: runId,
        git_sha: actualHead,
        git_dirty: gitDirtyBefore,
        command: suite.cmd.join(' '),
        cmd_args: suite.cmd,
        cwd: cwdRel,
        parser: suite.parser,
        toolchain: {moon: moonVer, node: process.version, platform: process.platform, arch: process.arch},
        archives,
        exit_code: res.status ?? -1,
        duration_ms: durationMs,
        parsed_ok: parsed.ok,
        parse_reason: parsed.reason,
        counts: parsed.counts,
        observed_exceptions: parsed.observedExceptions,
        declared_exceptions: suite.declared_exceptions ?? [],
      }
      writeFileSync(join(stageDir, `${suite.id}.json`), JSON.stringify(record, null, 2) + '\n', 'utf8')
    }
    // Atomically swap staged run directory into resultsDir so stale files cannot backfill missing suites.
    const backupDir = `${targetDir}.old-${runId}`
    const hadOld = existsSync(targetDir)
    if (hadOld) renameSync(targetDir, backupDir)
    try {
      renameSync(stageDir, targetDir)
    } catch (e) {
      if (hadOld && existsSync(backupDir) && !existsSync(targetDir)) renameSync(backupDir, targetDir)
      throw e
    }
    if (hadOld && existsSync(backupDir)) rmSync(backupDir, {recursive: true, force: true})
  } catch (e) {
    if (existsSync(stageDir)) rmSync(stageDir, {recursive: true, force: true})
    throw e
  }
}

mkdirSync(opts.resultsDir, {recursive: true})
const gitDirtyAfter = ((spawnSync('git', ['status', '--porcelain'], {encoding: 'utf8'}).stdout ?? '').trim().length > 0)
const suitesOut = []
let passedCount = 0, failedCount = 0, notRunCount = 0, exceptionCount = 0
let anyDirty = gitDirtyBefore || gitDirtyAfter
let runIdSeen = null
let toolchainSeen = null
let archivesMismatch = false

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
  const fail = reason => { failedCount++; suitesOut.push({id: suite.id, status: 'failed', reason, exit_code: rec?.exit_code ?? null}) }
  if (typeof rec.schema_version !== 'string' || rec.schema_version !== plan.schema_version) { fail('missing_or_wrong_schema_version'); continue }
  if (rec.id !== suite.id) { fail('suite_id_mismatch'); continue }
  if (rec.plan_sha256 !== planSha) { fail('plan_sha256_mismatch'); continue }
  if (!arraysEqual(rec.cmd_args, suite.cmd) || rec.command !== suite.cmd.join(' ')) { fail('command_mismatch'); continue }
  if ((rec.cwd ?? '.') !== (suite.cwd ?? '.')) { fail('cwd_mismatch'); continue }
  if (rec.parser !== suite.parser) { fail('parser_mismatch'); continue }
  if (typeof rec.git_sha !== 'string' || rec.git_sha !== effectiveSha) { fail('stale_git_sha'); continue }
  if (typeof rec.git_dirty !== 'boolean') { fail('missing_or_invalid_git_dirty'); continue }
  if (!rec.toolchain || typeof rec.toolchain !== 'object') { fail('missing_toolchain'); continue }
  for (const tk of ['moon', 'node', 'platform', 'arch']) {
    if (typeof rec.toolchain[tk] !== 'string' || !rec.toolchain[tk].trim()) {
      fail(`missing_toolchain_field:${tk}`)
      rec = null
      break
    }
  }
  if (!rec) continue
  if (toolchainSeen === null) {
    toolchainSeen = {
      moon: rec.toolchain.moon,
      node: rec.toolchain.node,
      platform: rec.toolchain.platform,
      arch: rec.toolchain.arch,
    }
  } else if (
    rec.toolchain.moon !== toolchainSeen.moon ||
    rec.toolchain.node !== toolchainSeen.node ||
    rec.toolchain.platform !== toolchainSeen.platform ||
    rec.toolchain.arch !== toolchainSeen.arch
  ) {
    fail('toolchain_mismatch')
    continue
  }
  if (!opts.offlineVerify) {
    if (rec.toolchain.platform !== process.platform || rec.toolchain.arch !== process.arch) {
      fail('platform_mismatch')
      continue
    }
    if (!syntheticTestMode && (rec.toolchain.node !== process.version || rec.toolchain.moon !== moonVer)) {
      fail('toolchain_version_mismatch')
      continue
    }
  }
  if (typeof rec.run_id !== 'string' || !rec.run_id) { fail('missing_run_id'); continue }
  if (runIdSeen === null) runIdSeen = rec.run_id
  else if (rec.run_id !== runIdSeen) { fail('mismatched_run_id'); continue }
  if (rec.git_dirty === true) anyDirty = true

  // Always check archive SHA-256 AND size_bytes consistency so missing/mismatched archives
  // ALWAYS block release_eligible, even when --require-archives is omitted in dev mode.
  const recLib = rec.archives?.mooncakes_library_zip?.sha256 ?? null
  const recCli = rec.archives?.standalone_cli_zip?.sha256 ?? null
  const recLibSize = rec.archives?.mooncakes_library_zip?.size_bytes
  const recCliSize = rec.archives?.standalone_cli_zip?.size_bytes
  const curLib = archives.mooncakes_library_zip?.sha256 ?? null
  const curCli = archives.standalone_cli_zip?.sha256 ?? null
  const curLibSize = archives.mooncakes_library_zip?.size_bytes
  const curCliSize = archives.standalone_cli_zip?.size_bytes
  const archiveConsistent = Boolean(
    rec.archives && typeof rec.archives === 'object' &&
    typeof recLib === 'string' && recLib.length === 64 &&
    typeof recCli === 'string' && recCli.length === 64 &&
    isPosSafeInt(recLibSize) && isPosSafeInt(recCliSize) &&
    curLib && curCli &&
    recLib === curLib && recCli === curCli &&
    recLibSize === curLibSize && recCliSize === curCliSize,
  )
  if (!archiveConsistent) {
    archivesMismatch = true
    if (opts.requireArchives) {
      fail('archive_sha256_mismatch')
      continue
    }
  }
  if (typeof rec.exit_code !== 'number' || rec.exit_code !== 0) {
    fail(`exit_${rec.exit_code ?? 'missing'}`)
    continue
  }
  if (rec.parsed_ok !== true) {
    fail(rec.parse_reason || 'parsed_ok_false')
    continue
  }
  const cv = validateCountsAgainstPlan(suite, rec)
  if (!cv.ok) { fail(cv.reason); continue }
  if (cv.isException) {
    exceptionCount++
    suitesOut.push({
      id: suite.id,
      status: 'declared_exception',
      exit_code: 0,
      command: rec.command,
      counts: rec.counts,
      observed_exceptions: rec.observed_exceptions,
    })
  } else {
    passedCount++
    suitesOut.push({
      id: suite.id,
      status: 'passed',
      exit_code: 0,
      command: rec.command,
      counts: rec.counts,
    })
  }
}

const checksOk = failedCount === 0 && notRunCount === 0 && (passedCount + exceptionCount === plan.required_suites.length)
const archivesOk = Boolean(archives.mooncakes_library_zip && archives.standalone_cli_zip) && !archivesMismatch
const releaseEligible = !syntheticTestMode && checksOk && !anyDirty && archivesOk

const manifest = {
  schema_version: plan.schema_version,
  kind: 'runtime_acceptance_evidence',
  attestation_note: 'SHA-256 digests and toolchain equality checks verify local consistency only; they do NOT constitute cryptographic signatures or supply-chain provenance attestations.',
  synthetic_test_mode: syntheticTestMode,
  offline_verify_mode: opts.offlineVerify,
  package: plan.package,
  plan_sha256: planSha,
  run_id: runIdSeen,
  git_sha: effectiveSha,
  git_dirty_before: gitDirtyBefore,
  git_dirty_after: gitDirtyAfter,
  any_dirty: anyDirty,
  toolchain: opts.offlineVerify && toolchainSeen ? toolchainSeen : {moon: moonVer, node: process.version, platform: process.platform, arch: process.arch},
  archives,
  summary: {
    required: plan.required_suites.length,
    passed: passedCount,
    declared_exception: exceptionCount,
    failed: failedCount,
    not_run: notRunCount,
    overall_ok: checksOk && (!anyDirty || opts.allowDirty),
    checks_ok: checksOk,
    archives_ok: archivesOk,
    release_eligible: releaseEligible,
  },
  suites: suitesOut,
  ci_coverage_mapping: plan.ci_coverage_mapping,
  declared_exceptions: plan.declared_exceptions,
  duplicate_key_coverage_matrix: plan.duplicate_key_coverage_matrix,
  external_or_manual_backlog: plan.external_or_manual_backlog,
}

atomicWriteJson(opts.out, manifest)
console.log(JSON.stringify({ok: manifest.summary.overall_ok, out: opts.out, summary: manifest.summary}))
if (opts.strict && (!checksOk || (anyDirty && !opts.allowDirty) || (opts.requireArchives && !archivesOk))) {
  process.exit(1)
}

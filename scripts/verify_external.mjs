import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Pure Node 24 external regression & disk-residual verification harness.
// Always parses structured JSON pass/residual/echo fields — never relies solely on exit code 0.

const failures = []
const summary = []

function record(name, ok, detail) {
  summary.push({name, ok, detail})
  if (!ok) failures.push({name, detail})
}

function runNode(args, options = {}) {
  const res = spawnSync(process.execPath, args, {
    encoding: 'utf8',
    ...options,
  })
  if (res.error) throw res.error
  return res
}

// 1. Verify explicit JS bridge artifact exists
const bridgePath = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
record('js-bridge-exists', existsSync(bridgePath), bridgePath)
if (!existsSync(bridgePath)) {
  console.error(JSON.stringify({ok: false, summary, failures}, null, 2))
  process.exit(1)
}

// 2. Evaluate dev & holdout benchmarks
for (const [label, args] of [
  ['evaluate-dev', ['evaluate.mjs', '--dev']],
  ['evaluate-holdout', ['evaluate.mjs']],
]) {
  const res = runNode(args)
  const line = res.stdout
    .split(/\r?\n/)
    .find(l => l.startsWith('trajectlint total '))
  if (res.status !== 0 || !line) {
    record(label, false, `status=${res.status} missing trajectlint total line`)
    continue
  }
  const stats = JSON.parse(line.slice('trajectlint total '.length))
  const ok = stats.miss === 0 && stats.residual === 0 && stats.damage === 0
  record(label, ok, stats)
}

// 3. External review suites (strictly inspect pass, residual, echo)
const reviewSpecs = [
  {file: 'review/boundary-23.mjs', expectedTotal: 23, allowedFailIds: ['R02', 'R03']},
  {file: 'review/check-0c2d594.mjs', expectedTotal: 14, allowedFailIds: []},
  {file: 'review/extra-47496d3.mjs', expectedTotal: 10, allowedFailIds: []},
  {file: 'review/new-13.mjs', expectedTotal: 13, allowedFailIds: []},
  {file: 'review/followup-13.mjs', expectedTotal: 13, allowedFailIds: []},
  {file: 'review/quarter14.mjs', expectedTotal: 14, allowedFailIds: []},
  {file: 'review/spacing84.mjs', expectedTotal: 6, allowedFailIds: []},
  {file: 'review/policy-email.mjs', expectedTotal: 15, allowedFailIds: []},
]

for (const spec of reviewSpecs) {
  const res = runNode([spec.file])
  if (res.status !== 0) {
    record(spec.file, false, `exit=${res.status} stderr=${res.stderr.trim()}`)
    continue
  }
  let rows
  try {
    rows = JSON.parse(res.stdout)
  } catch (err) {
    record(spec.file, false, `invalid JSON output: ${err.message}`)
    continue
  }
  if (!Array.isArray(rows) || rows.length !== spec.expectedTotal) {
    record(
      spec.file,
      false,
      `expected ${spec.expectedTotal} items, got ${Array.isArray(rows) ? rows.length : typeof rows}`,
    )
    continue
  }
  const allowed = new Set(spec.allowedFailIds)
  const unexpectedFails = []
  const declaredExceptions = []
  let residualCount = 0
  let echoCount = 0
  let passed = 0
  for (const row of rows) {
    const id = row.id ?? row.name ?? '(unknown)'
    if (row.residual === true) residualCount++
    if (row.echo === true) echoCount++
    if (row.pass === true) {
      passed++
    } else if (allowed.has(id)) {
      declaredExceptions.push(id)
    } else {
      unexpectedFails.push(id)
    }
  }
  const ok =
    unexpectedFails.length === 0 && residualCount === 0 && echoCount === 0
  record(spec.file, ok, {
    passed,
    total: rows.length,
    declaredExceptions,
    unexpectedFails,
    residualCount,
    echoCount,
  })
}

// 4. End-to-end CLI demo disk-residual & OTLP verification
const tmp = mkdtempSync(join(tmpdir(), 'trajectlint-ci-'))
try {
  const cleanFile = join(tmp, 'clean.jsonl')
  const redactRes = runNode([
    'cli.mjs',
    'examples/demo.jsonl',
    '--redact',
    cleanFile,
  ])
  let redactOk = redactRes.status === 0 && existsSync(cleanFile)
  let redactDetail = {}
  if (redactOk) {
    const report = JSON.parse(redactRes.stdout)
    const diskText = readFileSync(cleanFile, 'utf8')
    const hasSection = diskText.includes('Section 5.3.2.1')
    const forbidden = ['fake_sentinel', '192.168.1.25', 'ghp_', 'Bearer ']
    const leaked = forbidden.filter(tok => diskText.includes(tok))
    const recheckRes = runNode(['cli.mjs', cleanFile])
    const recheckReport =
      recheckRes.status === 0 ? JSON.parse(recheckRes.stdout) : null
    redactOk =
      report.before?.verdict === 'HOLD' &&
      report.after?.verdict === 'GO' &&
      report.verdict === 'GO' &&
      report.written === true &&
      hasSection &&
      leaked.length === 0 &&
      recheckRes.status === 0 &&
      recheckReport?.verdict === 'GO'
    redactDetail = {
      exit: redactRes.status,
      before: report.before?.verdict,
      after: report.after?.verdict,
      written: report.written,
      hasSection,
      leaked,
      recheckExit: recheckRes.status,
      recheckVerdict: recheckReport?.verdict ?? null,
    }
  } else {
    redactDetail = {exit: redactRes.status, written: existsSync(cleanFile)}
  }
  record('cli-demo-disk-residual', redactOk, redactDetail)

  const otlpRes = runNode(['cli.mjs', '--otlp', 'examples/otlp.json'])
  let otlpReport = null
  try {
    otlpReport = JSON.parse(otlpRes.stdout)
  } catch {
    otlpReport = null
  }
  const otlpOk = otlpRes.status === 1 && otlpReport?.verdict === 'HOLD'
  record('cli-otlp-hold', otlpOk, {
    exit: otlpRes.status,
    verdict: otlpReport?.verdict ?? null,
  })
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

console.log('=== External Verification Summary ===')
for (const item of summary) {
  const tag = item.ok ? 'PASS' : 'FAIL'
  console.log(`[${tag}] ${item.name} ${JSON.stringify(item.detail)}`)
}
console.log(
  JSON.stringify({
    ok: failures.length === 0,
    total_checks: summary.length,
    failed_checks: failures.length,
  }),
)

if (failures.length > 0) {
  process.exit(1)
}

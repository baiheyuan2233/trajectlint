// Black-box checks against an extracted replay kit. Only synthetic traces are used.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

const kit = resolve(process.argv[2] ?? '_build/replay')
const sample = name => JSON.parse(readFileSync(join(kit, 'samples', name + '.jsonl'), 'utf8'))
const tmp = mkdtempSync(join(tmpdir(), 'trajectlint scenarios '))
const results = []
const strict = ['--provenance-strict']
const marker = 'sample@trace.invalid'

function run(name, row, flags = strict, redact = false) {
  const file = join(tmp, name + '.jsonl')
  const dest = join(tmp, name + '-clean.jsonl')
  writeFileSync(file, JSON.stringify(row) + '\n')
  const args = ['cli.mjs', ...flags, file]
  if (redact) args.push('--redact', dest)
  const r = spawnSync(process.execPath, args, {cwd: join(kit, 'cli'), encoding: 'utf8', timeout: 15000})
  assert.ifError(r.error)
  assert(!(r.stdout + r.stderr).includes(marker), name)
  const report = JSON.parse(r.status === 2 ? r.stderr : r.stdout)
  const written = existsSync(dest)
  const j = report.before ?? report
  const result = {name, exit: r.status, verdict: report.verdict ?? 'ERR', written,
    rules: Object.keys(j.rule_counts ?? {}), counts: j.provenance?.unverifiable_citations}
  results.push(result)
  console.log(JSON.stringify(result))
  if (redact) {
    assert.equal(report.written, written)
    assert(report.before.findings.some(f => f.rule_id === 'R06-PII-EMAIL'))
    assert.equal(report.after.findings.some(f => f.rule_id === 'R06-PII-EMAIL'), false)
  }
  if (written) {
    const clean = readFileSync(dest, 'utf8')
    assert(!clean.includes(marker))
    assert(clean.includes('[REDACTED_EMAIL]'))
    return JSON.parse(clean)
  }
}

try {
  run('on-time', sample('02-on-time'))
  run('late', sample('01-late'))
  const invalid = sample('02-on-time')
  invalid.turns[0].content = {}
  run('bad-schema', invalid)
  const email = sample('05-email')
  assert(JSON.stringify(email).includes(marker))
  const clean = run('share', email, strict, true)
  run('rescan', clean)
  email.turns[1].tool_calls[1].delivered_at = sample('01-late').turns[1].tool_calls[1].delivered_at
  run('late-basic', email, [], true)
  run('late-strict', email, strict, true)
  const missing = sample('02-on-time')
  delete missing.turns[1].tool_calls[1].delivered_at
  run('no-delivery', missing)
  const overlap = sample('02-on-time')
  for (const call of overlap.turns[1].tool_calls) {
    call.execution_mode = 'sync'
    delete call.delivered_at
  }
  run('unmarked', overlap)
  for (const call of overlap.turns[1].tool_calls) call.parallel_group = 'pair'
  run('parallel', overlap)
  const trial = sample('02-on-time')
  const [first, second] = trial.turns[1].tool_calls
  Object.assign(first, {status:'failed', http_status:503, content:''})
  Object.assign(second, {started_at: first.delivered_at, url:first.url, tool_name:first.tool_name, retry_of:first.call_id})
  trial.turns[1].citations.shift()
  run('retry', trial)
  second.tool_name = 'different_tool'
  run('wrong-tool', trial)
} finally {
  rmSync(tmp, {recursive:true, force:true})
}

const expected = [
  ['on-time', 0], ['late', 1], ['bad-schema', 2],
  ['share', 0, true], ['rescan', 0], ['late-basic', 0, true], ['late-strict', 1],
  ['no-delivery', 1], ['unmarked', 0], ['parallel', 0], ['retry', 0], ['wrong-tool', 1]
]
assert.equal(results.length, expected.length)
for (const [i, [name, exit, written = false]] of expected.entries()) {
  const row = results[i]
  assert.equal(row.name, name)
  assert.equal(row.exit, exit, name)
  assert.equal(row.verdict, ['GO', 'HOLD', 'ERR'][exit], name)
  assert.equal(row.written, written, name)
}
const byName = Object.fromEntries(results.map(r => [r.name, r]))
for (const name of ['late', 'late-strict']) assert(byName[name].rules.includes('R08-FUTURE-EVIDENCE'))
assert.equal(byName['no-delivery'].counts, 1)
assert(byName['no-delivery'].rules.includes('R08-UNVERIFIABLE-EVIDENCE'))
assert(byName.unmarked.rules.includes('R01-CALL-OVERLAP'))
assert(!byName.parallel.rules.includes('R01-CALL-OVERLAP'))
assert(!byName.retry.rules.includes('R05-STATUS-CONFLICT'))
assert(byName['wrong-tool'].rules.includes('R05-STATUS-CONFLICT'))
assert(byName['wrong-tool'].rules.includes('R08-RETRY-TARGET-MISMATCH'))

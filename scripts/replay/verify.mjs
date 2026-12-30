import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {spawnSync} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {createAudit} from './engine.mjs'

const root = new URL('.', import.meta.url)
const read = file => readFileSync(new URL(file, root))
const manifest = JSON.parse(read('checksums.json'))
for (const [file, expected] of Object.entries(manifest.files)) {
  assert.equal(createHash('sha256').update(read(file)).digest('hex'), expected, file)
}
const html = read('TrajectLint.html').toString()
const bytes = Buffer.from(html.match(/atob\('([A-Za-z0-9+/=]+)'\)/)[1], 'base64')
// Node 20 lacks default WasmGC support. Never silently fall back on a bad binary.
const wasm = Number(process.versions.node.split('.')[0]) >= 22 ? createAudit(bytes) : null
function check(input, mode, stream) {
  const args = ['cli/cli.mjs', '--provenance-strict', ...(stream ? ['--stream'] : []), '-']
  const r = spawnSync(process.execPath, args, {
    cwd: fileURLToPath(root), input, encoding: 'utf8', timeout: 15000
  })
  assert.equal(r.status, mode === 'ERR' ? 2 : mode ? 1 : 0)
  if (mode === 'ERR') return
  const j = JSON.parse(r.stdout)
  assert.equal(j.verdict, mode ? 'HOLD' : 'GO')
  if (mode) assert.equal(j.rule_counts[mode], 1)
  return j
}
let count = 0
async function compare(input, expected) {
  const full = check(input, expected, false)
  assert.deepEqual(check(input, expected, true), full)
  if (wasm) {
    const run = () => wasm.read(new Blob([input]), undefined, 127)
    if (expected === 'ERR') await assert.rejects(run)
    else assert.deepEqual(await run(), full)
  }
  count++
}
const future = 'R08-FUTURE-EVIDENCE'
for (const [file, rule] of [
  ['01-late', future], ['02-on-time', null], ['03-equal', null],
  ['04-one-nanosecond-late', future], ['05-email', 'R06-PII-EMAIL'],
  ['06-missing', 'R08-ORPHAN-ANSWER-REF']
]) await compare(read('samples/' + file + '.jsonl'), rule)
const sample = JSON.parse(read('samples/03-equal.jsonl'))
for (const delta of [-1, 0, 1]) {
  const t = sample.turns[1]
  t.timestamp = '2026-12-01T00:00:06.500000000Z'
  t.tool_calls[1].delivered_at = '2026-12-01T08:00:06.' + (500000000 + delta) + '+08:00'
  await compare(JSON.stringify(sample) + '\n', delta > 0 ? future : null)
}
const valid = read('samples/03-equal.jsonl').toString()
await compare('{"id":"shadow",' + valid.slice(1), 'ERR')
const live = spawnSync(process.execPath, ['live.mjs', '--pipe'], {
  cwd: fileURLToPath(root), encoding: 'utf8', timeout: 30000
})
assert.equal(live.status, 0, live.stderr)
const rows = live.stdout.trim().split(/\r?\n/)
assert.equal(rows.length, 2)
await compare(rows[0], future)
await compare(rows[1], null)
assert.equal(count, 12)
if (wasm) {
  for (const [file,code] of [['01-late',1],['02-on-time',0],['05-email',1],['absent',2]]) {
    const result = spawnSync(process.execPath,['wait.mjs','samples/'+file+'.jsonl'],
      {cwd:fileURLToPath(root),encoding:'utf8',timeout:15000})
    assert.equal(result.status,code)
    if (code === 2) {
      assert(!result.stderr.includes('absent'))
    } else {
      const report = JSON.parse(result.stdout)
      assert.equal(report.simulation_only,true)
      assert.equal(report.original_verdict,code ? 'HOLD' : 'GO')
      assert.equal(report.policies.at(-1).verdict,file === '05-email' ? 'HOLD' : 'GO')
    }
  }
}
console.log(process.version, manifest.revision, count, 'batch + stream PASS',
  wasm ? 'WasmGC PASS' : 'WasmGC SKIPPED (requires Node 22+)')

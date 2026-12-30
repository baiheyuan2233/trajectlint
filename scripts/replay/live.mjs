// Self-built offline experiment. Two file reads, one explicitly delayed delivery.
import {readFile, mkdtemp, writeFile, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {spawnSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'
import {setTimeout as wait} from 'node:timers/promises'

const base = new URL('.', import.meta.url)
const pipe = process.argv[2] === '--pipe'
const template = JSON.parse(await readFile(new URL('samples/03-equal.jsonl', base), 'utf8'))
// Anchor once. Wall clock corrections cannot reorder events within this run.
const anchor = BigInt(Date.now()) * 1000000n
const start = process.hrtime.bigint()
const now = () => anchor + (process.hrtime.bigint() - start)
function iso(t) {
  return new Date(Number(t / 1000000n)).toISOString().slice(0, 19) +
    '.' + String(t % 1000000000n).padStart(9, '0') + 'Z'
}

const dir = await mkdtemp(join(tmpdir(), 'trajectlint-live-'))
async function run(early) {
  const trace = structuredClone(template)
  const [user, answer] = trace.turns
  user.timestamp = iso(now())
  const [stock, price] = answer.tool_calls
  async function fetchResult(call) {
    delete call.content
    delete call.delivered_at
    call.started_at = iso(now())
    const result = await readFile(join(dir, call.call_id + '.txt'), 'utf8')
    call.finished_at = iso(now())
    return () => {
      const t = now()
      call.content = result
      call.delivered_at = iso(t)
      return t
    }
  }
  const [sendStock, sendPrice] = await Promise.all([fetchResult(stock), fetchResult(price)])
  sendStock()
  let delivered
  if (!early) delivered = sendPrice()
  await wait(5)
  const answered = now()
  answer.timestamp = iso(answered)
  if (early) {
    await wait(5)
    delivered = sendPrice()
  }
  assert(early ? delivered > answered : delivered < answered)
  const file = join(dir, early ? 'late.jsonl' : 'on-time.jsonl')
  await writeFile(file, JSON.stringify(trace) + '\n')
  function audit(strict) {
    const args = ['cli/cli.mjs', ...(strict ? ['--provenance-strict'] : []), file]
    const r = spawnSync(process.execPath, args, {
      cwd: fileURLToPath(base), encoding: 'utf8', timeout: 15000
    })
    assert.equal(r.status, strict && early ? 1 : 0)
    return JSON.parse(r.stdout)
  }
  const basic = audit(false)
  const strict = audit(true)
  assert.equal(basic.verdict, 'GO')
  assert.equal(strict.verdict, early ? 'HOLD' : 'GO')
  if (early) assert.equal(strict.rule_counts['R08-FUTURE-EVIDENCE'], 1)
  if (pipe) console.log(JSON.stringify(trace))
  else console.log(early ? '先回答' : '先交付', answer.content, '交付减回答',
    String(delivered - answered), 'ns', '基础', basic.verdict, '严格', strict.verdict,
    Object.keys(strict.rule_counts).join(','))
}
try {
  for (const call of template.turns[1].tool_calls) {
    await writeFile(join(dir, call.call_id + '.txt'), call.content)
  }
  await run(true)
  await run(false)
  if (!pipe) console.log('可拖入离线网页复验的两份 JSONL 位于', dir)
} finally {
  if (pipe) await rm(dir, {recursive: true, force: true})
}

import {spawnSync} from 'node:child_process'
import {createReadStream, mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {pathToFileURL} from 'node:url'

// Scale & resource curve benchmark (1k / 10k / 50k rows x 0% / 5% / 20% duplicate call_id rates)
// with explicit memory budget guard (default 1,536 MiB RSS). Records stopped points cleanly.

const BUDGET_KIB = 1536 * 1024
const bridgePath = resolve('_build/js/release/build/cmd/bridge/bridge.js')

function makeRow(i, dupRate) {
  const isDup = dupRate > 0 && ((i % 100) < dupRate)
  const cid = isDup ? `dup_${i % 20}` : `u_${i}`
  return JSON.stringify({
    id: `sc_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [cid],
    turns: [
      {turn_index: 1, role: 'user', timestamp: '2026-12-29T00:00:00Z', content: 'scale check'},
      {
        turn_index: 2, role: 'assistant', timestamp: '2026-12-29T00:00:05Z', content: 'ok',
        citations: [{claim_id: `cl_${i}`, call_ids: [cid], role: 'supporting'}],
        tool_calls: [{call_id: cid, tool_name: 'fetch', url: `https://s.invalid/${i}`, status: 'success', started_at: '2026-12-29T00:00:01Z', finished_at: '2026-12-29T00:00:02Z', http_status: 200, content: 'Synthetic scale-curve payload exceeding sixty-four UTF-8 bytes cleanly.'}],
      },
    ],
  })
}

async function worker(mode, rows, dupRate, filePath) {
  const m = await import(pathToFileURL(bridgePath))
  const t0 = performance.now()
  let out = ''
  if (mode === 'b1') {
    const h = m.stream_begin(true)
    const rs = createReadStream(filePath, {highWaterMark: 65536})
    const dec = new TextDecoder('utf-8', {fatal: true})
    let pending = ''
    for await (const raw of rs) {
      const text = dec.decode(raw, {stream: true})
      const nl = text.lastIndexOf('\n')
      if (nl === -1) { pending += text; continue }
      const chunk = pending ? pending + text.slice(0, nl + 1) : text.slice(0, nl + 1)
      pending = text.slice(nl + 1)
      const err = m.stream_feed(h, chunk)
      if (err !== '') throw new Error(err)
      if (process.resourceUsage().maxRSS > BUDGET_KIB) {
        m.stream_abort(h)
        console.log(JSON.stringify({mode, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS}))
        return
      }
    }
    const rem = pending + dec.decode()
    if (rem) { const e = m.stream_feed(h, rem); if (e !== '') throw new Error(e) }
    out = m.stream_finish(h)
  } else {
    const h = m.b2_begin(true)
    const pass = async fn => {
      const rs = createReadStream(filePath, {highWaterMark: 65536})
      const dec = new TextDecoder('utf-8', {fatal: true})
      let pending = ''
      for await (const raw of rs) {
        const text = dec.decode(raw, {stream: true})
        const nl = text.lastIndexOf('\n')
        if (nl === -1) { pending += text; continue }
        const chunk = pending ? pending + text.slice(0, nl + 1) : text.slice(0, nl + 1)
        pending = text.slice(nl + 1)
        const err = fn(h, chunk)
        if (err !== '') throw new Error(err)
        if (process.resourceUsage().maxRSS > BUDGET_KIB) return false
      }
      const rem = pending + dec.decode()
      if (rem) { const e = fn(h, rem); if (e !== '') throw new Error(e) }
      return true
    }
    const ok1 = await pass(m.b2_feed_pass1)
    if (!ok1) { m.b2_abort(h); console.log(JSON.stringify({mode, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS})); return }
    const eb = m.b2_begin_pass2(h)
    if (eb !== '') throw new Error(eb)
    const ok2 = await pass(m.b2_feed_pass2)
    if (!ok2) { m.b2_abort(h); console.log(JSON.stringify({mode, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS})); return }
    out = m.b2_finish(h)
  }
  const rep = JSON.parse(out)
  const ms = performance.now() - t0
  console.log(JSON.stringify({
    mode, rows, dup_pct: dupRate, status: 'ok',
    verdict: rep.verdict, ms: Number(ms.toFixed(2)),
    maxRSS_KiB: process.resourceUsage().maxRSS,
    findings_returned: rep.findings.length,
    p0_count: rep.p0_count,
  }))
}

const args = process.argv.slice(2)
if (args[0] === '--worker') {
  await worker(args[1], Number(args[2]), Number(args[3]), args[4])
} else {
  const dir = mkdtempSync(join(os.tmpdir(), 'tl-scale-'))
  try {
    const out = []
    for (const rows of [1000, 10000, 50000]) {
      for (const dupRate of [0, 5, 20]) {
        const f = join(dir, `r_${rows}_${dupRate}.jsonl`)
        const lines = new Array(rows)
        for (let i = 0; i < rows; i++) lines[i] = makeRow(i, dupRate)
        const data = lines.join('\n')
        writeFileSync(f, data, 'utf8')
        const bytes = Buffer.byteLength(data, 'utf8')
        for (const mode of ['b1', 'b2']) {
          const p = spawnSync(process.execPath, [process.argv[1], '--worker', mode, String(rows), String(dupRate), f], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
          if (p.status !== 0) {
            out.push({mode, rows, dup_pct: dupRate, bytes, status: 'error', error: (p.stderr || '').slice(0, 200)})
          } else {
            out.push({bytes, ...JSON.parse(p.stdout.trim())})
          }
        }
        rmSync(f, {force: true})
      }
    }
    const payload = {
      env: {platform: os.platform(), arch: os.arch(), node: process.version},
      memory_budget_KiB: BUDGET_KIB,
      max_findings_default: 2000,
      results: out,
    }
    writeFileSync('docs/scale-curve-summary.json', JSON.stringify(payload, null, 2) + '\n', 'utf8')
    console.log(JSON.stringify(payload, null, 2))
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
}

import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {createReadStream, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {pathToFileURL} from 'node:url'

// Stage C balanced 4-pair benchmark (ABC, CBA, ACB, BCA = 12 fresh child processes).
// - Shares identical 10,000-row / 60,000-call / 60,000-citation fixture across A (full), B (B1 byte:65536),
//   and C (B2 incremental streaming Pass-1 + Pass-2 with 128-bit snapshot verification, zero readFileSync).
// - Reports standard median (mean of middle 2), upper median (sorted[2]), all 4 paired ratios,
//   worst pair, raw JSON, layer breakdown, cold vs steady, and >=3/4 stability gate.

function makeTimestamp(baseSec) {
  return new Date(Date.UTC(2026, 11, 29, 0, 0, 0) + baseSec * 1000).toISOString()
}

function makeTraj(i) {
  const base = i * 30
  const cidOk = `c_${i}_ok`, cidP1 = `c_${i}_p1`, cidP2 = `c_${i}_p2`, cidFail = `c_${i}_fail`, cidRetry = `c_${i}_retry`, cidAsync = `c_${i}_async`
  return JSON.stringify({
    id: `bench_traj_${i}`, overall_status: 'success', unresolved_items: [],
    referenced_call_ids: [cidOk, cidP1, cidP2, cidRetry, cidAsync],
    turns: [
      {turn_index: 1, role: 'user', timestamp: makeTimestamp(base), content: 'Fetch and compare synthetic docs.'},
      {
        turn_index: 2, role: 'assistant', timestamp: makeTimestamp(base + 6),
        content: 'Fetched primary docs and queued async task.',
        citations: [{claim_id: `cl_${i}_1`, call_ids: [cidOk, cidP1, cidP2], role: 'supporting'}],
        tool_calls: [
          {call_id: cidOk, tool_name: 'http_fetch', url: `https://a.invalid/${i}`, status: 'success', started_at: makeTimestamp(base + 1), finished_at: makeTimestamp(base + 2), http_status: 200, content: 'Synthetic primary document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
          {call_id: cidP1, tool_name: 'http_fetch', url: `https://b.invalid/${i}`, status: 'success', parallel_group: 'pg1', started_at: makeTimestamp(base + 2), finished_at: makeTimestamp(base + 5), http_status: 200, content: 'Synthetic parallel document one exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
          {call_id: cidP2, tool_name: 'http_fetch', url: `https://c.invalid/${i}`, status: 'success', parallel_group: 'pg1', started_at: makeTimestamp(base + 3), finished_at: makeTimestamp(base + 4), http_status: 200, content: 'Synthetic parallel document two exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
          {call_id: cidAsync, tool_name: 'bg_worker', url: `https://jobs.invalid/${i}`, status: 'success', execution_mode: 'async', started_at: makeTimestamp(base + 2), finished_at: makeTimestamp(base + 10), delivered_at: makeTimestamp(base + 11), http_status: 200, content: 'Synthetic async worker result payload exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
        ],
      },
      {turn_index: 3, role: 'user', timestamp: makeTimestamp(base + 12), content: 'Check retry and async result.'},
      {
        turn_index: 4, role: 'assistant', timestamp: makeTimestamp(base + 20),
        content: 'Verified recovered retry and async result alongside earlier doc.',
        citations: [{claim_id: `cl_${i}_2`, call_ids: [cidOk, cidRetry, cidAsync], role: 'supporting'}],
        tool_calls: [
          {call_id: cidFail, tool_name: 'http_fetch', url: `https://d.invalid/${i}`, status: 'failed', started_at: makeTimestamp(base + 13), finished_at: makeTimestamp(base + 14), http_status: 503, content: '', error_snippet: '503 Temporary Upstream'},
          {call_id: cidRetry, tool_name: 'http_fetch', url: `https://d.invalid/${i}`, retry_of: cidFail, status: 'success', started_at: makeTimestamp(base + 15), finished_at: makeTimestamp(base + 18), http_status: 200, content: 'Synthetic recovered retry document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
        ],
      },
    ],
  })
}

function generateBatch(count) {
  const lines = new Array(count)
  for (let i = 0; i < count; i++) lines[i] = makeTraj(i)
  return lines.join('\n')
}

const stdMedian4 = arr => { const s = [...arr].sort((a, b) => a - b); return Number(((s[1] + s[2]) / 2).toFixed(2)) }
const upperMedian4 = arr => { const s = [...arr].sort((a, b) => a - b); return s[2] }
const medianOdd = arr => { const s = [...arr].sort((a, b) => a - b); return s[Math.floor(s.length / 2)] }

async function streamFileChunks(filePath, chunkBytes, onChunk) {
  const decoder = new TextDecoder('utf-8', {fatal: true})
  const rs = createReadStream(filePath, {highWaterMark: chunkBytes})
  let pending = ''
  for await (const raw of rs) {
    const text = decoder.decode(raw, {stream: true})
    const lastNl = text.lastIndexOf('\n')
    if (lastNl === -1) { pending += text; continue }
    const complete = pending ? pending + text.slice(0, lastNl + 1) : text.slice(0, lastNl + 1)
    pending = text.slice(lastNl + 1)
    onChunk(complete)
  }
  const rem = pending + decoder.decode()
  if (rem.length > 0) onChunk(rem)
}

async function worker(mode, filePath, runs) {
  const mod = await import(pathToFileURL(resolve('_build/js/release/build/cmd/bridge/bridge.js')))
  const allTimes = []
  const layers = []
  for (let j = 0; j <= runs; j++) {
    let parsed, totalMs = 0, readMs = 0, auditMs = 0, finishMs = 0
    if (mode === 'full') {
      const t0 = performance.now()
      const payload = readFileSync(filePath, 'utf8')
      const t1 = performance.now()
      const out = mod.audit_provenance(payload, true)
      const t2 = performance.now()
      parsed = JSON.parse(out)
      readMs = t1 - t0; auditMs = t2 - t1; totalMs = t2 - t0
    } else if (mode === 'byte:65536') {
      const t0 = performance.now()
      const h = mod.stream_begin(true)
      await streamFileChunks(filePath, 65536, chunk => {
        const tf = performance.now()
        const err = mod.stream_feed(h, chunk)
        auditMs += performance.now() - tf
        if (err !== '') throw new Error(`B1 feed err: ${err}`)
      })
      const tf1 = performance.now()
      const rawOut = mod.stream_finish(h)
      finishMs = performance.now() - tf1
      parsed = JSON.parse(rawOut)
      totalMs = performance.now() - t0
      readMs = Math.max(0, totalMs - auditMs - finishMs)
    } else if (mode === 'b2-stream') {
      const t0 = performance.now()
      const h = mod.b2_begin(true)
      await streamFileChunks(filePath, 65536, chunk => {
        const tf = performance.now()
        const err = mod.b2_feed_pass1(h, chunk)
        auditMs += performance.now() - tf
        if (err !== '') throw new Error(`B2 p1 err: ${err}`)
      })
      const tb = mod.b2_begin_pass2(h)
      if (tb !== '') throw new Error(`B2 begin_pass2 err: ${tb}`)
      await streamFileChunks(filePath, 65536, chunk => {
        const tf = performance.now()
        const err = mod.b2_feed_pass2(h, chunk)
        auditMs += performance.now() - tf
        if (err !== '') throw new Error(`B2 p2 err: ${err}`)
      })
      const tf1 = performance.now()
      const rawOut = mod.b2_finish(h)
      finishMs = performance.now() - tf1
      if (!rawOut) throw new Error('B2 finish returned empty (snapshot mismatch)')
      parsed = JSON.parse(rawOut)
      totalMs = performance.now() - t0
      readMs = Math.max(0, totalMs - auditMs - finishMs)
    } else {
      throw new Error(`unknown mode: ${mode}`)
    }
    if (parsed.verdict !== 'GO' || parsed.total_trajectories !== 10000 || parsed.total_calls !== 60000 || parsed.provenance.verified_citations !== 60000) {
      throw new Error(`counter assertion failed in ${mode}`)
    }
    allTimes.push(Number(totalMs.toFixed(2)))
    if (j > 0) layers.push({read: Number(readMs.toFixed(2)), audit: Number(auditMs.toFixed(2)), finish: Number(finishMs.toFixed(2))})
  }
  const steady = allTimes.slice(1)
  console.log(JSON.stringify({
    mode,
    cold_ms: allTimes[0],
    steady_ms: steady,
    steady_median_ms: medianOdd(steady),
    median_layers_ms: {
      read_slice: medianOdd(layers.map(x => x.read)),
      audit: medianOdd(layers.map(x => x.audit)),
      finish: medianOdd(layers.map(x => x.finish)),
    },
    maxRSS_KiB: process.resourceUsage().maxRSS,
  }))
}

const args = process.argv.slice(2)
if (args[0] === '--worker') {
  await worker(args[1], args[2], Number(args[3] || 5))
} else {
  const dir = mkdtempSync(join(os.tmpdir(), 'tl-bal-c-'))
  try {
    const file = join(dir, '10k.jsonl')
    const data = generateBatch(10000)
    writeFileSync(file, data, 'utf8')
    const sha256 = createHash('sha256').update(data).digest('hex')
    const bytes = Buffer.byteLength(data, 'utf8')
    const map = {A: 'full', B: 'byte:65536', C: 'b2-stream'}
    const records = []
    for (const order of ['ABC', 'CBA', 'ACB', 'BCA']) {
      for (const key of order) {
        const p = spawnSync(process.execPath, [process.argv[1], '--worker', map[key], file, '5'], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
        if (p.status !== 0) throw new Error(`${key} failed: ${p.stderr}`)
        records.push({order, key, ...JSON.parse(p.stdout.trim())})
      }
    }
    const summary = {}
    const pairs = {}
    for (const k of ['A', 'B', 'C']) {
      const rs = records.filter(x => x.key === k)
      const msArr = rs.map(x => x.steady_median_ms)
      const rssArr = rs.map(x => x.maxRSS_KiB)
      summary[k] = {
        mode: map[k],
        std_median_ms: stdMedian4(msArr),
        upper_median_ms: upperMedian4(msArr),
        std_median_rss_KiB: stdMedian4(rssArr),
        upper_median_rss_KiB: upperMedian4(rssArr),
      }
    }
    for (const k of ['B', 'C']) {
      const ra = records.filter(x => x.key === 'A')
      const rk = records.filter(x => x.key === k)
      const ps = []
      let passed = 0
      for (let i = 0; i < 4; i++) {
        const dt = Number((((rk[i].steady_median_ms / ra[i].steady_median_ms) - 1) * 100).toFixed(2))
        const dr = Number(((1 - (rk[i].maxRSS_KiB / ra[i].maxRSS_KiB)) * 100).toFixed(2))
        const ok = dt <= 10 && dr >= 20
        if (ok) passed++
        ps.push({pair: i + 1, time_delta_pct: dt, rss_drop_pct: dr, both_pass: ok})
      }
      summary[k].delta_time_pct_std = Number((((summary[k].std_median_ms / summary.A.std_median_ms) - 1) * 100).toFixed(2))
      summary[k].drop_rss_pct_std = Number(((1 - (summary[k].std_median_rss_KiB / summary.A.std_median_rss_KiB)) * 100).toFixed(2))
      summary[k].pairs_passing = `${passed}/4`
      summary[k].stable_pass_3_of_4 = passed >= 3
      pairs[k] = ps
    }
    console.log(JSON.stringify({
      env: {platform: os.platform(), arch: os.arch(), cpus: os.cpus().length, cpu_model: os.cpus()[0]?.model ?? 'unknown', node: process.version},
      fixture: {rows: 10000, calls: 60000, verified_citations: 60000, bytes, sha256},
      orders: ['ABC', 'CBA', 'ACB', 'BCA'],
      summary,
      pairs,
      records,
    }, null, 2))
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
}

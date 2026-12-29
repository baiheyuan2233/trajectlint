import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {createReadStream, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {pathToFileURL} from 'node:url'

// Stage C balanced 4-pair benchmark (ABC, CBA, ACB, BCA = 12 fresh child processes).
// - Unified stop endpoint: ALL 3 modes stop timing AFTER `JSON.parse(out)` so comparison is apples-to-apples.
// - Per-layer breakdown: read_ms, decode_ms, scan_audit_ms, report_finish_ms, json_parse_ms.
// - Threshold gate (`time <= +10%` AND `RSS drop >= 20%`) evaluated on UNROUNDED ratios.
// - Reports per-run RSS arrays and full RSS spread honestly.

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

const stdMedian4Raw = arr => { const s = [...arr].sort((a, b) => a - b); return (s[1] + s[2]) / 2 }
const upperMedian4Raw = arr => [...arr].sort((a, b) => a - b)[2]
const medianOdd = arr => { const s = [...arr].sort((a, b) => a - b); return s[Math.floor(s.length / 2)] }

async function streamFileChunks(filePath, chunkBytes, onChunk, timers) {
  const decoder = new TextDecoder('utf-8', {fatal: true})
  const rs = createReadStream(filePath, {highWaterMark: chunkBytes})
  let pending = ''
  for await (const raw of rs) {
    const td0 = performance.now()
    const text = decoder.decode(raw, {stream: true})
    timers.decode += performance.now() - td0
    const lastNl = text.lastIndexOf('\n')
    if (lastNl === -1) { pending += text; continue }
    const complete = pending ? pending + text.slice(0, lastNl + 1) : text.slice(0, lastNl + 1)
    pending = text.slice(lastNl + 1)
    onChunk(complete)
  }
  const td1 = performance.now()
  const rem = pending + decoder.decode()
  timers.decode += performance.now() - td1
  if (rem.length > 0) onChunk(rem)
}

async function worker(mode, filePath, runs) {
  const mod = await import(pathToFileURL(resolve('_build/js/release/build/cmd/bridge/bridge.js')))
  const allTimes = []
  const layers = []
  for (let j = 0; j <= runs; j++) {
    let parsed
    const timers = {read: 0, decode: 0, audit: 0, finish: 0, parse: 0}
    const t0 = performance.now()
    if (mode === 'full') {
      const tr0 = performance.now()
      const rawBuf = readFileSync(filePath)
      const tr1 = performance.now()
      const payload = new TextDecoder('utf-8', {fatal: true}).decode(rawBuf)
      const tr2 = performance.now()
      const out = mod.audit_provenance(payload, true)
      const tr3 = performance.now()
      parsed = JSON.parse(out)
      const tr4 = performance.now()
      timers.read = tr1 - tr0
      timers.decode = tr2 - tr1
      timers.audit = tr3 - tr2
      timers.parse = tr4 - tr3
    } else if (mode === 'byte:65536') {
      const h = mod.stream_begin(true)
      await streamFileChunks(filePath, 65536, chunk => {
        const tf = performance.now()
        const err = mod.stream_feed(h, chunk)
        timers.audit += performance.now() - tf
        if (err !== '') throw new Error(`B1 feed err: ${err}`)
      }, timers)
      const tf1 = performance.now()
      const rawOut = mod.stream_finish(h)
      const tf2 = performance.now()
      parsed = JSON.parse(rawOut)
      const tf3 = performance.now()
      timers.finish = tf2 - tf1
      timers.parse = tf3 - tf2
    } else if (mode === 'b2-stream') {
      const h = mod.b2_begin(true)
      await streamFileChunks(filePath, 65536, chunk => {
        const tf = performance.now()
        const err = mod.b2_feed_pass1(h, chunk)
        timers.audit += performance.now() - tf
        if (err !== '') throw new Error(`B2 p1 err: ${err}`)
      }, timers)
      const tb0 = performance.now()
      const tb = mod.b2_begin_pass2(h)
      timers.finish += performance.now() - tb0
      if (tb !== '') throw new Error(`B2 begin_pass2 err: ${tb}`)
      await streamFileChunks(filePath, 65536, chunk => {
        const tf = performance.now()
        const err = mod.b2_feed_pass2(h, chunk)
        timers.audit += performance.now() - tf
        if (err !== '') throw new Error(`B2 p2 err: ${err}`)
      }, timers)
      const tf1 = performance.now()
      const rawOut = mod.b2_finish(h)
      const tf2 = performance.now()
      if (!rawOut) throw new Error('B2 finish returned empty (snapshot mismatch)')
      parsed = JSON.parse(rawOut)
      const tf3 = performance.now()
      timers.finish += tf2 - tf1
      timers.parse = tf3 - tf2
    } else {
      throw new Error(`unknown mode: ${mode}`)
    }
    const totalMs = performance.now() - t0
    if (mode !== 'full') {
      timers.read = Math.max(0, totalMs - timers.decode - timers.audit - timers.finish - timers.parse)
    }
    if (parsed.verdict !== 'GO' || parsed.total_trajectories !== 10000 || parsed.total_calls !== 60000 || parsed.provenance.verified_citations !== 60000) {
      throw new Error(`counter assertion failed in ${mode}`)
    }
    allTimes.push(totalMs)
    if (j > 0) layers.push(timers)
  }
  const steady = allTimes.slice(1)
  console.log(JSON.stringify({
    mode,
    cold_ms: Number(allTimes[0].toFixed(2)),
    steady_ms: steady.map(x => Number(x.toFixed(2))),
    steady_median_ms_raw: medianOdd(steady),
    steady_median_ms: Number(medianOdd(steady).toFixed(2)),
    median_layers_ms: {
      read_ms: Number(medianOdd(layers.map(x => x.read)).toFixed(2)),
      decode_ms: Number(medianOdd(layers.map(x => x.decode)).toFixed(2)),
      scan_audit_ms: Number(medianOdd(layers.map(x => x.audit)).toFixed(2)),
      report_finish_ms: Number(medianOdd(layers.map(x => x.finish)).toFixed(2)),
      json_parse_ms: Number(medianOdd(layers.map(x => x.parse)).toFixed(2)),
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
      const msArr = rs.map(x => x.steady_median_ms_raw)
      const rssArr = rs.map(x => x.maxRSS_KiB)
      summary[k] = {
        mode: map[k],
        std_median_ms: Number(stdMedian4Raw(msArr).toFixed(2)),
        upper_median_ms: Number(upperMedian4Raw(msArr).toFixed(2)),
        std_median_rss_KiB: stdMedian4Raw(rssArr),
        upper_median_rss_KiB: upperMedian4Raw(rssArr),
        per_run_rss_KiB: rssArr,
        rss_spread_KiB: Math.max(...rssArr) - Math.min(...rssArr),
      }
    }
    const aMsRaw = stdMedian4Raw(records.filter(x => x.key === 'A').map(x => x.steady_median_ms_raw))
    const aRssRaw = stdMedian4Raw(records.filter(x => x.key === 'A').map(x => x.maxRSS_KiB))
    for (const k of ['B', 'C']) {
      const ra = records.filter(x => x.key === 'A')
      const rk = records.filter(x => x.key === k)
      const ps = []
      let passed = 0
      for (let i = 0; i < 4; i++) {
        // Gate evaluated strictly on UNROUNDED ratios
        const dtRaw = (rk[i].steady_median_ms_raw / ra[i].steady_median_ms_raw) - 1
        const drRaw = 1 - (rk[i].maxRSS_KiB / ra[i].maxRSS_KiB)
        const ok = dtRaw <= 0.10 && drRaw >= 0.20
        if (ok) passed++
        ps.push({pair: i + 1, time_delta_pct: Number((dtRaw * 100).toFixed(2)), rss_drop_pct: Number((drRaw * 100).toFixed(2)), both_pass: ok})
      }
      const kMsRaw = stdMedian4Raw(rk.map(x => x.steady_median_ms_raw))
      const kRssRaw = stdMedian4Raw(rk.map(x => x.maxRSS_KiB))
      summary[k].delta_time_pct_std = Number((((kMsRaw / aMsRaw) - 1) * 100).toFixed(2))
      summary[k].drop_rss_pct_std = Number(((1 - (kRssRaw / aRssRaw)) * 100).toFixed(2))
      summary[k].pairs_passing = `${passed}/4`
      summary[k].stable_pass_3_of_4 = passed >= 3
      pairs[k] = ps
    }
    console.log(JSON.stringify({
      env: {platform: os.platform(), arch: os.arch(), cpus: os.cpus().length, cpu_model: os.cpus()[0]?.model ?? 'unknown', node: process.version},
      timing_endpoint: 'after_JSON_parse_all_modes',
      threshold_rounding: 'unrounded_ratios',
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

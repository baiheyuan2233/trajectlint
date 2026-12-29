import {spawnSync} from 'node:child_process'
import {createReadStream, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {pathToFileURL} from 'node:url'

// Stage B balanced alternating benchmark harness (AB, BA, AB, BA = 4 pairs / 8 fresh child processes).
// Separates cold-start (run 0) from steady-state (runs 1..5), reports median/min/max/spread,
// compares line chunks (64/256/1024) vs byte chunks (64KiB/256KiB/1MiB) with single TextDecoder,
// and measures layer timings (read/slice, feed/audit, finish/report) plus workload variations.

function makeTimestamp(baseSec) {
  return new Date(Date.UTC(2026, 11, 29, 0, 0, 0) + baseSec * 1000).toISOString()
}

function makeTraj(i, {dupEvery = 0, refMode = 'multi'} = {}) {
  const base = i * 30
  const isDup = dupEvery > 0 && i > 0 && i % dupEvery === 0
  const cidOk = isDup ? 'c_0_ok' : `c_${i}_ok`
  const cidP1 = `c_${i}_p1`, cidP2 = `c_${i}_p2`, cidFail = `c_${i}_fail`, cidRetry = `c_${i}_retry`, cidAsync = `c_${i}_async`
  const c1Ids = refMode === 'zero' ? [] : refMode === 'one' ? [cidOk] : [cidOk, cidP1, cidP2]
  const c2Ids = refMode === 'zero' ? [] : refMode === 'one' ? [cidOk] : [cidOk, cidRetry, cidAsync]
  return JSON.stringify({
    id: `bench_traj_${i}`, overall_status: 'success', unresolved_items: [],
    referenced_call_ids: refMode === 'zero' ? [] : [cidOk, cidP1, cidP2, cidRetry, cidAsync],
    turns: [
      {turn_index: 1, role: 'user', timestamp: makeTimestamp(base), content: 'Fetch and compare synthetic docs.'},
      {
        turn_index: 2, role: 'assistant', timestamp: makeTimestamp(base + 6),
        content: 'Fetched primary docs and queued async task.',
        citations: c1Ids.length ? [{claim_id: `cl_${i}_1`, call_ids: c1Ids, role: 'supporting'}] : [],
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
        citations: c2Ids.length ? [{claim_id: `cl_${i}_2`, call_ids: c2Ids, role: 'supporting'}] : [],
        tool_calls: [
          {call_id: cidFail, tool_name: 'http_fetch', url: `https://d.invalid/${i}`, status: 'failed', started_at: makeTimestamp(base + 13), finished_at: makeTimestamp(base + 14), http_status: 503, content: '', error_snippet: '503 Temporary Upstream'},
          {call_id: cidRetry, tool_name: 'http_fetch', url: `https://d.invalid/${i}`, retry_of: cidFail, status: 'success', started_at: makeTimestamp(base + 15), finished_at: makeTimestamp(base + 18), http_status: 200, content: 'Synthetic recovered retry document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
        ],
      },
    ],
  })
}

function generateBatch(count, opts = {}) {
  const lines = new Array(count)
  for (let i = 0; i < count; i++) lines[i] = makeTraj(i, opts)
  return lines.join('\n')
}

function generateLongTraj(callCount) {
  const calls = []
  const cids = []
  for (let i = 0; i < callCount; i++) {
    const cid = `long_c_${i}`
    cids.push(cid)
    calls.push({
      call_id: cid, tool_name: 'http_fetch', url: `https://long.invalid/${i}`, status: 'success',
      started_at: makeTimestamp(1 + i * 2), finished_at: makeTimestamp(2 + i * 2),
      http_status: 200, content: `Synthetic long-trajectory document #${i} exceeding sixty-four UTF-8 bytes for benchmark.`,
    })
  }
  return JSON.stringify({
    id: 'bench_long_1', overall_status: 'success', unresolved_items: [], referenced_call_ids: cids,
    turns: [
      {turn_index: 1, role: 'user', timestamp: makeTimestamp(0), content: 'Long trajectory benchmark.'},
      {turn_index: 2, role: 'assistant', timestamp: makeTimestamp(callCount * 2 + 10), content: 'Done.', tool_calls: calls, citations: [{claim_id: 'cl_long', call_ids: cids, role: 'supporting'}]},
    ],
  })
}

const median = arr => { const s = [...arr].sort((a, b) => a - b); return s[Math.floor(s.length / 2)] }
const statsOf = arr => {
  const s = [...arr].sort((a, b) => a - b)
  return {min: s[0], median: s[Math.floor(s.length / 2)], max: s[s.length - 1], spread: Number((s[s.length - 1] - s[0]).toFixed(2))}
}

async function runByteStream(mod, filePath, chunkBytes, strict = true) {
  const t0 = performance.now()
  let readMs = 0, feedMs = 0
  const h = mod.stream_begin(strict)
  const decoder = new TextDecoder('utf-8', {fatal: true})
  const rs = createReadStream(filePath, {highWaterMark: chunkBytes})
  let pending = ''
  for await (const raw of rs) {
    const tr0 = performance.now()
    const text = decoder.decode(raw, {stream: true})
    const lastNl = text.lastIndexOf('\n')
    if (lastNl === -1) {
      pending += text
      readMs += performance.now() - tr0
      continue
    }
    const complete = pending ? pending + text.slice(0, lastNl + 1) : text.slice(0, lastNl + 1)
    pending = text.slice(lastNl + 1)
    readMs += performance.now() - tr0
    const tf0 = performance.now()
    const err = mod.stream_feed(h, complete)
    feedMs += performance.now() - tf0
    if (err !== '') throw new Error(`stream_feed err: ${err}`)
  }
  const tail = decoder.decode()
  const rem = pending + tail
  if (rem.length > 0) {
    const tf0 = performance.now()
    const err = mod.stream_feed(h, rem)
    feedMs += performance.now() - tf0
    if (err !== '') throw new Error(`stream_feed tail err: ${err}`)
  }
  const tf1 = performance.now()
  const rawOut = mod.stream_finish(h)
  const finishMs = performance.now() - tf1
  const t1 = performance.now()
  const parsed = JSON.parse(rawOut)
  return {parsed, total_ms: t1 - t0, read_slice_ms: readMs, feed_audit_ms: feedMs, finish_report_ms: finishMs}
}

async function runLineStream(mod, filePath, batchLines, strict = true) {
  const t0 = performance.now()
  let readMs = 0, feedMs = 0
  const h = mod.stream_begin(strict)
  const decoder = new TextDecoder('utf-8', {fatal: true})
  const rs = createReadStream(filePath, {highWaterMark: 256 * 1024})
  let pending = ''
  let acc = []
  for await (const raw of rs) {
    let tr0 = performance.now()
    const text = pending + decoder.decode(raw, {stream: true})
    let start = 0
    while (true) {
      const nl = text.indexOf('\n', start)
      if (nl === -1) break
      acc.push(text.slice(start, nl))
      start = nl + 1
      if (acc.length === batchLines) {
        const chunk = acc.join('\n') + '\n'
        acc = []
        readMs += performance.now() - tr0
        const tf0 = performance.now()
        const err = mod.stream_feed(h, chunk)
        feedMs += performance.now() - tf0
        if (err !== '') throw new Error(`stream_feed err: ${err}`)
        tr0 = performance.now()
      }
    }
    pending = text.slice(start)
    readMs += performance.now() - tr0
  }
  const rem = pending + decoder.decode()
  if (rem.length > 0) acc.push(rem)
  if (acc.length > 0) {
    const tf0 = performance.now()
    const err = mod.stream_feed(h, acc.join('\n'))
    feedMs += performance.now() - tf0
    if (err !== '') throw new Error(`stream_feed tail err: ${err}`)
  }
  const tf1 = performance.now()
  const rawOut = mod.stream_finish(h)
  const finishMs = performance.now() - tf1
  const t1 = performance.now()
  return {parsed: JSON.parse(rawOut), total_ms: t1 - t0, read_slice_ms: readMs, feed_audit_ms: feedMs, finish_report_ms: finishMs}
}

async function worker(mode, filePath, runs, expectedRows, expectedVerdict = 'GO') {
  const mod = await import(pathToFileURL(resolve('_build/js/release/build/cmd/bridge/bridge.js')))
  const allTimes = []
  const layerSamples = []
  for (let j = 0; j <= runs; j++) {
    let res
    if (mode === 'full') {
      const t0 = performance.now()
      const payload = readFileSync(filePath, 'utf8')
      const t1 = performance.now()
      const out = mod.audit_provenance(payload, true)
      const t2 = performance.now()
      const parsed = JSON.parse(out)
      res = {parsed, total_ms: t2 - t0, read_slice_ms: t1 - t0, feed_audit_ms: t2 - t1, finish_report_ms: 0}
    } else if (mode.startsWith('byte:')) {
      const sz = Number(mode.split(':')[1])
      res = await runByteStream(mod, filePath, sz, true)
    } else if (mode.startsWith('lines:')) {
      const n = Number(mode.split(':')[1])
      res = await runLineStream(mod, filePath, n, true)
    } else if (mode === 'b2-twopass') {
      if (typeof mod.b2_scan_dup_ids !== 'function' || typeof mod.b2_stream_begin !== 'function') {
        throw new Error('b2 exports missing')
      }
      const t0 = performance.now()
      const st0 = statSync(filePath)
      const p1Raw = readFileSync(filePath, 'utf8')
      const t1 = performance.now()
      const dupJson = mod.b2_scan_dup_ids(p1Raw)
      const st1 = statSync(filePath)
      if (st0.size !== st1.size || st0.mtimeMs !== st1.mtimeMs) {
        throw new Error('input file changed between B2 pass 1 and pass 2')
      }
      const t2 = performance.now()
      const h = mod.b2_stream_begin(dupJson, true)
      const decoder = new TextDecoder('utf-8', {fatal: true})
      const rs = createReadStream(filePath, {highWaterMark: 65536})
      let pending = ''
      for await (const raw of rs) {
        const text = decoder.decode(raw, {stream: true})
        const lastNl = text.lastIndexOf('\n')
        if (lastNl === -1) { pending += text; continue }
        const complete = pending ? pending + text.slice(0, lastNl + 1) : text.slice(0, lastNl + 1)
        pending = text.slice(lastNl + 1)
        const err = mod.stream_feed(h, complete)
        if (err !== '') throw new Error(`b2 stream_feed err: ${err}`)
      }
      const rem = pending + decoder.decode()
      if (rem.length > 0) {
        const err = mod.stream_feed(h, rem)
        if (err !== '') throw new Error(`b2 stream_feed tail err: ${err}`)
      }
      const rawOut = mod.stream_finish(h)
      const t3 = performance.now()
      res = {parsed: JSON.parse(rawOut), total_ms: t3 - t0, read_slice_ms: t1 - t0, feed_audit_ms: (t2 - t1) + (t3 - t2), finish_report_ms: 0}
    } else {
      throw new Error(`unknown mode: ${mode}`)
    }
    if (res.parsed.total_trajectories !== expectedRows || (expectedVerdict && res.parsed.verdict !== expectedVerdict)) {
      throw new Error(`unexpected result in ${mode}: verdict=${res.parsed.verdict} rows=${res.parsed.total_trajectories}`)
    }
    allTimes.push(Number(res.total_ms.toFixed(2)))
    if (j > 0) layerSamples.push({r: Number(res.read_slice_ms.toFixed(2)), a: Number(res.feed_audit_ms.toFixed(2)), f: Number(res.finish_report_ms.toFixed(2))})
  }
  const cold_ms = allTimes[0]
  const steady_ms = allTimes.slice(1)
  console.log(JSON.stringify({
    mode,
    cold_ms,
    steady_ms,
    steady_stats: statsOf(steady_ms),
    median_layers_ms: {
      read_slice: median(layerSamples.map(x => x.r)),
      feed_audit: median(layerSamples.map(x => x.a)),
      finish_report: median(layerSamples.map(x => x.f)),
    },
    maxRSS_KiB: process.resourceUsage().maxRSS,
  }))
}

const args = process.argv.slice(2)
if (args[0] === '--worker') {
  await worker(args[1], args[2], Number(args[3]), Number(args[4]), args[5] || 'GO')
} else {
  const runsIdx = args.indexOf('--runs')
  const runs = runsIdx !== -1 ? Number(args[runsIdx + 1]) : 5
  const includeMatrix = args.includes('--matrix')
  const dir = mkdtempSync(join(os.tmpdir(), 'tl-bench-stageb-'))
  try {
    const file10k = join(dir, '10k.jsonl')
    writeFileSync(file10k, generateBatch(10000), 'utf8')
    const bytes10k = readFileSync(file10k).length

    const spawnW = (mode, file, r, n, exp = 'GO') => {
      const p = spawnSync(process.execPath, [process.argv[1], '--worker', mode, file, String(r), String(n), exp], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
      if (p.status !== 0) throw new Error(`worker ${mode} failed: ${p.stderr || p.stdout}`)
      return JSON.parse(p.stdout.trim())
    }

    // 4 balanced pairs (AB, BA, AB, BA = 8 fresh child processes) for 10k full vs byte:65536
    const sequence = ['full', 'byte:65536', 'byte:65536', 'full', 'full', 'byte:65536', 'byte:65536', 'full']
    const pairs = sequence.map(m => spawnW(m, file10k, runs, 10000))
    const fullRuns = pairs.filter(x => x.mode === 'full')
    const streamRuns = pairs.filter(x => x.mode === 'byte:65536')
    const fullMs = median(fullRuns.map(x => x.steady_stats.median))
    const streamMs = median(streamRuns.map(x => x.steady_stats.median))
    const fullRss = median(fullRuns.map(x => x.maxRSS_KiB))
    const streamRss = median(streamRuns.map(x => x.maxRSS_KiB))
    const rssDropPct = Number((((fullRss - streamRss) / fullRss) * 100).toFixed(2))
    const timeDeltaPct = Number((((streamMs - fullMs) / fullMs) * 100).toFixed(2))

    const report = {
      env: {
        platform: os.platform(), arch: os.arch(), cpus: os.cpus().length,
        cpu_model: os.cpus()[0]?.model ?? 'unknown', node: process.version,
        fixture_10k_bytes: bytes10k, sequence: 'AB,BA,AB,BA', warmup_runs: 1, timed_runs: runs,
      },
      primary_10k: {
        full_steady_ms: statsOf(fullRuns.map(x => x.steady_stats.median)),
        full_cold_ms: statsOf(fullRuns.map(x => x.cold_ms)),
        full_rss_KiB: statsOf(fullRuns.map(x => x.maxRSS_KiB)),
        stream_byte64k_steady_ms: statsOf(streamRuns.map(x => x.steady_stats.median)),
        stream_byte64k_cold_ms: statsOf(streamRuns.map(x => x.cold_ms)),
        stream_byte64k_rss_KiB: statsOf(streamRuns.map(x => x.maxRSS_KiB)),
        rss_reduction_pct: rssDropPct,
        time_delta_pct: timeDeltaPct,
        meets_rss_target_20pct: rssDropPct >= 20,
        meets_time_target_10pct: timeDeltaPct <= 10,
      },
      raw_pairs: pairs,
    }

    if (includeMatrix) {
      const chunkMatrix = []
      for (const mode of ['lines:64', 'lines:256', 'lines:1024', 'byte:65536', 'byte:262144', 'byte:1048576']) {
        chunkMatrix.push(spawnW(mode, file10k, 3, 10000))
      }
      const workloads = {}
      const f1k = join(dir, '1k.jsonl'); writeFileSync(f1k, generateBatch(1000))
      const fLong = join(dir, 'long2k.jsonl'); writeFileSync(fLong, generateLongTraj(2000))
      const fDup1 = join(dir, 'dup1.jsonl'); writeFileSync(fDup1, generateBatch(2000, {dupEvery: 100}))
      const fDup20 = join(dir, 'dup20.jsonl'); writeFileSync(fDup20, generateBatch(2000, {dupEvery: 5}))
      const fRef0 = join(dir, 'ref0.jsonl'); writeFileSync(fRef0, generateBatch(2000, {refMode: 'zero'}))
      const fRef1 = join(dir, 'ref1.jsonl'); writeFileSync(fRef1, generateBatch(2000, {refMode: 'one'}))
      workloads['1k_full'] = spawnW('full', f1k, 3, 1000)
      workloads['1k_stream'] = spawnW('byte:262144', f1k, 3, 1000)
      workloads['long_2000calls_stream'] = spawnW('byte:262144', fLong, 3, 1)
      workloads['2k_dup1pct_stream'] = spawnW('byte:262144', fDup1, 3, 2000, 'HOLD')
      workloads['2k_dup20pct_stream'] = spawnW('byte:262144', fDup20, 3, 2000, 'HOLD')
      workloads['2k_ref0_stream'] = spawnW('byte:262144', fRef0, 3, 2000, 'HOLD')
      workloads['2k_ref1_stream'] = spawnW('byte:262144', fRef1, 3, 2000, 'GO')
      report.chunk_matrix_10k = chunkMatrix
      report.workloads = workloads
    }
    console.log(JSON.stringify(report, null, 2))
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
}

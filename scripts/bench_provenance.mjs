import {spawnSync} from 'node:child_process'
import {createReadStream, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {createInterface} from 'node:readline'
import os from 'node:os'
import {join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {pathToFileURL} from 'node:url'

// Reproducible isolated-process benchmark comparing full-batch vs streaming `ProvenanceStreamSession`.
// Pre-generates the 10k JSONL fixture file in a separate setup step, runs 3 ALTERNATING rounds
// of fresh child processes (1 warmup + 5 timed runs each), and measures actual CLI worker RSS.

function makeTimestamp(baseSec) {
  return new Date(Date.UTC(2026, 11, 29, 0, 0, 0) + baseSec * 1000).toISOString()
}

function generateBatch(count) {
  const lines = []
  for (let i = 0; i < count; i++) {
    const base = i * 30
    const cidOk = `c_${i}_ok`, cidP1 = `c_${i}_p1`, cidP2 = `c_${i}_p2`, cidFail = `c_${i}_fail`, cidRetry = `c_${i}_retry`, cidAsync = `c_${i}_async`
    lines.push(JSON.stringify({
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
    }))
  }
  return lines.join('\n')
}

const median = arr => { const s = [...arr].sort((a, b) => a - b); return s[Math.floor(s.length / 2)] }

async function worker(mode, profile, filePath, runs) {
  const bridgeRel = profile === 'release'
    ? '_build/js/release/build/cmd/bridge/bridge.js'
    : '_build/js/debug/build/cmd/bridge/bridge.js'
  const mod = await import(pathToFileURL(resolve(bridgeRel)))

  if (mode === 'full') {
    const times = []
    for (let j = 0; j <= runs; j++) {
      const t0 = performance.now()
      const payload = readFileSync(filePath, 'utf8')
      const parsed = JSON.parse(mod.audit_provenance(payload, true))
      if (parsed.verdict !== 'GO' || parsed.total_trajectories !== 10000 || parsed.provenance.verified_citations !== 60000) {
        throw new Error(`unexpected full result: ${JSON.stringify(parsed.provenance)}`)
      }
      if (j > 0) times.push(Number((performance.now() - t0).toFixed(2)))
    }
    console.log(JSON.stringify({mode, profile, runs_ms: times, median_ms: median(times), maxRSS_KiB: process.resourceUsage().maxRSS}))
    return
  }

  if (mode === 'stream256') {
    const times = []
    for (let j = 0; j <= runs; j++) {
      const t0 = performance.now()
      const h = mod.stream_begin(true)
      let batch = []
      for await (const line of createInterface({input: createReadStream(filePath, 'utf8'), crlfDelay: Infinity})) {
        batch.push(line)
        if (batch.length === 256) {
          const err = mod.stream_feed(h, batch.join('\n') + '\n')
          if (err !== '') throw new Error(`stream_feed err: ${err}`)
          batch = []
        }
      }
      if (batch.length > 0) {
        const err = mod.stream_feed(h, batch.join('\n'))
        if (err !== '') throw new Error(`stream_feed err: ${err}`)
      }
      const parsed = JSON.parse(mod.stream_finish(h))
      if (parsed.verdict !== 'GO' || parsed.total_trajectories !== 10000 || parsed.provenance.verified_citations !== 60000) {
        throw new Error(`unexpected stream result: ${JSON.stringify(parsed.provenance)}`)
      }
      if (j > 0) times.push(Number((performance.now() - t0).toFixed(2)))
    }
    console.log(JSON.stringify({mode, profile, runs_ms: times, median_ms: median(times), maxRSS_KiB: process.resourceUsage().maxRSS}))
    return
  }

  if (mode === 'cli-worker') {
    // Runs CLI inside THIS worker process so maxRSS accurately reflects the real CLI worker!
    const t0 = performance.now()
    const modPath = pathToFileURL(resolve('cli.mjs')).href
    process.argv = [process.execPath, 'cli.mjs', '--stream', '--provenance-strict', filePath]
    const origLog = console.log
    let out = ''
    console.log = s => { out += s }
    await import(modPath)
    console.log = origLog
    const parsed = JSON.parse(out)
    if (parsed.verdict !== 'GO' || parsed.total_trajectories !== 10000) throw new Error('cli-worker failed')
    console.log(JSON.stringify({mode: 'cli-stream-10k', elapsed_ms: Number((performance.now() - t0).toFixed(2)), maxRSS_KiB: process.resourceUsage().maxRSS}))
  }
}

const args = process.argv.slice(2)
if (args[0] === '--worker') {
  await worker(args[1], args[2], args[3], Number(args[4]))
} else {
  const runsIdx = args.indexOf('--runs')
  const runs = runsIdx !== -1 ? Number(args[runsIdx + 1]) : 5
  const dir = mkdtempSync(join(os.tmpdir(), 'tl-bench-10k-'))
  try {
    const file10k = join(dir, 'fixture10k.jsonl')
    writeFileSync(file10k, generateBatch(10000), 'utf8')
    const rounds = []
    for (let r = 1; r <= 3; r++) {
      const f = spawnSync(process.execPath, [process.argv[1], '--worker', 'full', 'release', file10k, String(runs)], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
      if (f.status !== 0) throw new Error(`full failed: ${f.stderr}`)
      const s = spawnSync(process.execPath, [process.argv[1], '--worker', 'stream256', 'release', file10k, String(runs)], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
      if (s.status !== 0) throw new Error(`stream failed: ${s.stderr}`)
      rounds.push({round: r, full: JSON.parse(f.stdout.trim()), stream256: JSON.parse(s.stdout.trim())})
    }
    const cliW = spawnSync(process.execPath, [process.argv[1], '--worker', 'cli-worker', 'debug', file10k, '1'], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
    const cliRes = cliW.status === 0 ? JSON.parse(cliW.stdout.trim()) : {error: cliW.stderr}

    const fullRssMed = median(rounds.map(x => x.full.maxRSS_KiB))
    const streamRssMed = median(rounds.map(x => x.stream256.maxRSS_KiB))
    const fullMsMed = median(rounds.map(x => x.full.median_ms))
    const streamMsMed = median(rounds.map(x => x.stream256.median_ms))
    const rssDropPct = Number((((fullRssMed - streamRssMed) / fullRssMed) * 100).toFixed(2))
    const timeDeltaPct = Number((((streamMsMed - fullMsMed) / fullMsMed) * 100).toFixed(2))

    console.log(JSON.stringify({
      env: {
        platform: os.platform(), arch: os.arch(), cpus: os.cpus().length,
        cpu_model: os.cpus()[0]?.model ?? 'unknown', node: process.version,
        alternating_rounds: 3, warmup_runs: 1, timed_runs_per_round: runs,
      },
      summary: {
        full_median_ms: fullMsMed,
        stream256_median_ms: streamMsMed,
        time_delta_pct: timeDeltaPct,
        full_median_maxRSS_KiB: fullRssMed,
        stream256_median_maxRSS_KiB: streamRssMed,
        rss_reduction_pct: rssDropPct,
        meets_rss_target_20pct: rssDropPct >= 20,
        meets_time_target_10pct: timeDeltaPct <= 10,
      },
      cli_worker_10k: cliRes,
      rounds,
    }, null, 2))
  } finally {
    rmSync(dir, {recursive: true, force: true})
  }
}

import {spawnSync} from 'node:child_process'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'

// Reproducible isolated-process scale & memory benchmark for Answer-level Evidence Provenance.
// Usage:
//   node scripts/bench_provenance.mjs [--profile debug|release|both] [--runs 5]
//   (Each scale runs inside a fresh Node child process so maxRSS is never polluted by earlier scales.)

function makeTimestamp(baseSec) {
  return new Date(Date.UTC(2026, 11, 29, 0, 0, 0) + baseSec * 1000).toISOString()
}

function generateBatch(count) {
  const lines = []
  for (let i = 0; i < count; i++) {
    const base = i * 30
    const cidOk = `c_${i}_ok`
    const cidP1 = `c_${i}_p1`
    const cidP2 = `c_${i}_p2`
    const cidFail = `c_${i}_fail`
    const cidRetry = `c_${i}_retry`
    const cidAsync = `c_${i}_async`
    const row = {
      id: `bench_traj_${i}`,
      overall_status: 'success',
      unresolved_items: [],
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
    }
    lines.push(JSON.stringify(row))
  }
  return lines.join('\n')
}

function generateSingleLong(calls) {
  const turns = []
  const refs = []
  let t = 0
  for (let i = 0; i < calls; i++) {
    const cid = `long_c_${i}`
    refs.push(cid)
    turns.push({turn_index: i * 2 + 1, role: 'user', timestamp: makeTimestamp(t), content: 'Fetch next synthetic doc.'})
    turns.push({
      turn_index: i * 2 + 2, role: 'assistant', timestamp: makeTimestamp(t + 4 + (i % 3)),
      content: `Verified synthetic document number ${i}.`,
      citations: [{claim_id: `long_cl_${i}`, call_ids: [cid], role: 'supporting'}],
      tool_calls: [
        {call_id: cid, tool_name: 'http_fetch', url: `https://long.invalid/${i}`, status: 'success', started_at: makeTimestamp(t + 1), finished_at: makeTimestamp(t + 2), http_status: 200, content: `Synthetic single-long-trajectory document #${i} body exceeding sixty-four UTF-8 bytes cleanly.`},
      ],
    })
    t += 8
  }
  return JSON.stringify({id: 'bench_single_long', overall_status: 'success', unresolved_items: [], referenced_call_ids: refs, turns})
}

function generateLongFieldBatch(trajectories, bodyBytes) {
  const lines = []
  const pad = 'Synthetic log line mimicking real agent observation output without secrets. '
  const reps = Math.ceil(bodyBytes / pad.length)
  for (let i = 0; i < trajectories; i++) {
    const base = i * 20
    const cid = `lf_${i}_c1`
    const body = (`Obs #${i}: ` + pad.repeat(reps)).slice(0, bodyBytes)
    lines.push(JSON.stringify({
      id: `bench_lf_${i}`,
      overall_status: 'success',
      unresolved_items: [],
      referenced_call_ids: [cid],
      turns: [
        {turn_index: 1, role: 'user', timestamp: makeTimestamp(base), content: 'Inspect large synthetic observation.'},
        {
          turn_index: 2, role: 'assistant', timestamp: makeTimestamp(base + 5 + (i % 3)),
          content: 'Reviewed synthetic observation cleanly.',
          citations: [{claim_id: `lf_cl_${i}`, call_ids: [cid], role: 'supporting'}],
          tool_calls: [
            {call_id: cid, tool_name: 'http_fetch', url: `https://lf.invalid/${i}`, status: 'success', started_at: makeTimestamp(base + 1), finished_at: makeTimestamp(base + 2), http_status: 200, content: body},
          ],
        },
      ],
    }))
  }
  return lines.join('\n')
}

function median(values) {
  const sorted = [...values].sort((a, b) => a - b)
  return sorted[Math.floor(sorted.length / 2)]
}

async function runWorker(profile, kind, scale, runs) {
  const payload = kind === 'long'
    ? generateSingleLong(scale)
    : kind === 'longfield'
      ? generateLongFieldBatch(scale, 163840)
      : generateBatch(scale)
  const expectedTraj = kind === 'long' ? 1 : scale
  const expectedCalls = kind === 'long' ? scale : kind === 'longfield' ? scale : scale * 6
  const expectedCits = expectedCalls
  const bytes = Buffer.byteLength(payload, 'utf8')

  if (kind === 'cli') {
    const tmp = mkdtempSync(join(os.tmpdir(), 'tl-bench-cli-'))
    const file = join(tmp, 'data.jsonl')
    writeFileSync(file, payload, 'utf8')
    try {
      const checkRun = () => {
        const t0 = performance.now()
        const r = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', file], {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
        const t1 = performance.now()
        if (r.status !== 0) throw new Error(`cli failed exit=${r.status}: ${r.stderr}`)
        const parsed = JSON.parse(r.stdout)
        if (parsed.verdict !== 'GO' || parsed.provenance.verified_citations !== expectedCits) {
          throw new Error(`cli unexpected verdict/count: ${JSON.stringify(parsed.provenance)}`)
        }
        return t1 - t0
      }
      checkRun() // warmup
      const times = []
      for (let i = 0; i < runs; i++) times.push(checkRun())
      const medMs = Number(median(times).toFixed(2))
      console.log(JSON.stringify({
        profile: 'debug-cli-e2e',
        kind: 'batch-cli',
        trajectories: expectedTraj,
        calls: expectedCalls,
        citations: expectedCits,
        bytes,
        median_ms: medMs,
        mib_per_s: Number(((bytes / (1024 * 1024)) / (medMs / 1000)).toFixed(2)),
        traj_per_s: Number((expectedTraj / (medMs / 1000)).toFixed(0)),
        runs_ms: times.map(x => Number(x.toFixed(2))),
        verified_ok: true,
        maxRSS_KiB: process.resourceUsage().maxRSS,
      }))
    } finally {
      rmSync(tmp, {recursive: true, force: true})
    }
    return
  }

  const bridgeRel = profile === 'release'
    ? '_build/js/release/build/cmd/bridge/bridge.js'
    : '_build/js/debug/build/cmd/bridge/bridge.js'
  const mod = await import(`file:///${resolve(bridgeRel).replace(/\\/g, '/')}`)
  const auditProvenance = mod.audit_provenance

  const invoke = () => {
    const t0 = performance.now()
    const out = auditProvenance(payload, true)
    const t1 = performance.now()
    if (!out) throw new Error('empty output from audit_provenance')
    const parsed = JSON.parse(out)
    if (parsed.verdict !== 'GO' || parsed.provenance.verified_citations !== expectedCits) {
      throw new Error(`unexpected result: verdict=${parsed.verdict} verified=${parsed.provenance.verified_citations} expected=${expectedCits}`)
    }
    return t1 - t0
  }

  invoke() // warmup
  const times = []
  for (let i = 0; i < runs; i++) times.push(invoke())
  const medMs = Number(median(times).toFixed(2))
  const ru = process.resourceUsage()
  console.log(JSON.stringify({
    profile: `js-${profile}-bridge`,
    kind,
    trajectories: expectedTraj,
    calls: expectedCalls,
    citations: expectedCits,
    bytes,
    median_ms: medMs,
    mib_per_s: Number(((bytes / (1024 * 1024)) / (medMs / 1000)).toFixed(2)),
    traj_per_s: Number((expectedTraj / (medMs / 1000)).toFixed(0)),
    runs_ms: times.map(x => Number(x.toFixed(2))),
    verified_ok: true,
    maxRSS_KiB: ru.maxRSS,
    rss_MiB: Number((process.memoryUsage().rss / (1024 * 1024)).toFixed(1)),
  }))
}

const args = process.argv.slice(2)
if (args[0] === '--worker') {
  await runWorker(args[1], args[2], Number(args[3]), Number(args[4]))
} else {
  const profIdx = args.indexOf('--profile')
  const profileArg = profIdx !== -1 ? args[profIdx + 1] : 'both'
  const runsIdx = args.indexOf('--runs')
  const runs = runsIdx !== -1 ? Number(args[runsIdx + 1]) : 5
  const profiles = profileArg === 'both' ? ['debug', 'release'] : [profileArg]

  const moonVer = spawnSync('moon', ['version'], {encoding: 'utf8'})
  const results = []
  for (const profile of profiles) {
    for (const [kind, scale] of [['batch', 100], ['batch', 1000], ['batch', 5000], ['batch', 10000], ['long', 2000], ['longfield', 16]]) {
      const r = spawnSync(process.execPath, [process.argv[1], '--worker', profile, kind, String(scale), String(runs)], {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
      if (r.status !== 0) throw new Error(`worker failed (${profile} ${kind} ${scale}): ${r.stderr}`)
      results.push(JSON.parse(r.stdout.trim()))
    }
  }
  for (const scale of [100, 1000]) {
    const r = spawnSync(process.execPath, [process.argv[1], '--worker', 'debug', 'cli', String(scale), String(runs)], {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
    if (r.status !== 0) throw new Error(`cli worker failed (${scale}): ${r.stderr}`)
    results.push(JSON.parse(r.stdout.trim()))
  }

  console.log(JSON.stringify({
    env: {
      platform: os.platform(),
      arch: os.arch(),
      cpus: os.cpus().length,
      cpu_model: os.cpus()[0]?.model ?? 'unknown',
      node: process.version,
      moon: (moonVer.stdout || '').trim() || 'unknown',
      runs_per_scale: runs,
      warmup_runs: 1,
      isolated_process_per_scale: true,
    },
    strict_provenance: true,
    results,
  }, null, 2))
}

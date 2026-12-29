import {performance} from 'node:perf_hooks'
import {audit_provenance} from '../_build/js/debug/build/cmd/bridge/bridge.js'

// Reproducible scale benchmark for Answer-level Evidence Provenance (strict mode).
// Generates multi-turn synthetic trajectories with parallel groups, async deliveries,
// explicit retry_of recoveries, and verified cross-turn citations.

function makeTimestamp(baseSec) {
  const d = new Date(Date.UTC(2026, 11, 29, 0, 0, 0) + baseSec * 1000)
  return d.toISOString()
}

function generateDataset(count) {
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
          turn_index: 2,
          role: 'assistant',
          timestamp: makeTimestamp(base + 6),
          content: 'Fetched primary docs and queued async task.',
          citations: [{claim_id: `cl_${i}_1`, call_ids: [cidOk, cidP1, cidP2], role: 'supporting'}],
          tool_calls: [
            {
              call_id: cidOk, tool_name: 'http_fetch', url: `https://a.invalid/${i}`,
              status: 'success', started_at: makeTimestamp(base + 1), finished_at: makeTimestamp(base + 2),
              http_status: 200, content: 'Synthetic primary document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.',
            },
            {
              call_id: cidP1, tool_name: 'http_fetch', url: `https://b.invalid/${i}`,
              status: 'success', parallel_group: 'pg1',
              started_at: makeTimestamp(base + 2), finished_at: makeTimestamp(base + 5),
              http_status: 200, content: 'Synthetic parallel document one exceeding sixty-four UTF-8 bytes cleanly for benchmark.',
            },
            {
              call_id: cidP2, tool_name: 'http_fetch', url: `https://c.invalid/${i}`,
              status: 'success', parallel_group: 'pg1',
              started_at: makeTimestamp(base + 3), finished_at: makeTimestamp(base + 4),
              http_status: 200, content: 'Synthetic parallel document two exceeding sixty-four UTF-8 bytes cleanly for benchmark.',
            },
            {
              call_id: cidAsync, tool_name: 'bg_worker', url: `https://jobs.invalid/${i}`,
              status: 'success', execution_mode: 'async',
              started_at: makeTimestamp(base + 2), finished_at: makeTimestamp(base + 10),
              delivered_at: makeTimestamp(base + 11),
              http_status: 200, content: 'Synthetic async worker result payload exceeding sixty-four UTF-8 bytes cleanly for benchmark.',
            },
          ],
        },
        {turn_index: 3, role: 'user', timestamp: makeTimestamp(base + 12), content: 'Check retry and async result.'},
        {
          turn_index: 4,
          role: 'assistant',
          timestamp: makeTimestamp(base + 20),
          content: 'Verified recovered retry and async result alongside earlier doc.',
          citations: [{claim_id: `cl_${i}_2`, call_ids: [cidOk, cidRetry, cidAsync], role: 'supporting'}],
          tool_calls: [
            {
              call_id: cidFail, tool_name: 'http_fetch', url: `https://d.invalid/${i}`,
              status: 'failed', started_at: makeTimestamp(base + 13), finished_at: makeTimestamp(base + 14),
              http_status: 503, content: '', error_snippet: '503 Temporary Upstream',
            },
            {
              call_id: cidRetry, tool_name: 'http_fetch', url: `https://d.invalid/${i}`,
              retry_of: cidFail, status: 'success',
              started_at: makeTimestamp(base + 15), finished_at: makeTimestamp(base + 18),
              http_status: 200, content: 'Synthetic recovered retry document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.',
            },
          ],
        },
      ],
    }
    lines.push(JSON.stringify(row))
  }
  return lines.join('\n')
}

function median(values) {
  const sorted = [...values].sort((a, b) => a - b)
  return sorted[Math.floor(sorted.length / 2)]
}

const results = []
for (const n of [100, 1000, 5000]) {
  const payload = generateDataset(n)
  const bytes = Buffer.byteLength(payload, 'utf8')
  // Warmup
  const warm = JSON.parse(audit_provenance(payload, true))
  if (warm.verdict !== 'GO' || warm.provenance.verified_citations !== n * 6) {
    throw new Error(`unexpected warmup result for n=${n}: ${JSON.stringify(warm.provenance)}`)
  }
  const times = []
  for (let run = 0; run < 3; run++) {
    const t0 = performance.now()
    const out = audit_provenance(payload, true)
    const t1 = performance.now()
    if (!out) throw new Error(`empty output for n=${n}`)
    times.push(t1 - t0)
  }
  const medMs = Number(median(times).toFixed(2))
  const mibPerSec = Number(((bytes / (1024 * 1024)) / (medMs / 1000)).toFixed(2))
  const trajPerSec = Number((n / (medMs / 1000)).toFixed(0))
  results.push({
    trajectories: n,
    calls: n * 6,
    citations: n * 6,
    bytes,
    median_ms: medMs,
    mib_per_s: mibPerSec,
    traj_per_s: trajPerSec,
    runs_ms: times.map(x => Number(x.toFixed(2))),
  })
}

console.log(JSON.stringify({mode: 'js-debug-bridge', strict_provenance: true, results}, null, 2))

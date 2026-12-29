import {spawnSync} from 'node:child_process'
import {createReadStream, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {dirname, join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {pathToFileURL, fileURLToPath} from 'node:url'

// Scale & resource curve benchmark + verifiable 18-point gate (`scripts/bench_scale_curve.mjs`).
// - Default output path: `_build/bench/scale-curve.json` (NEVER dirties `docs/`).
// - `--profile light` (default): 1 call/row (`1k/10k/50k` x `0%/5%/20%` dup x `b1/b2` = 18 points).
//   NOTE: 50k light rows (50k calls) is NOT equivalent to 10k multi6 rows (60k calls).
// - `--profile multi6`: 6 calls/row equal-load structure (`--rows 1000,10000` default).
// - `--verify`: fails non-zero unless ALL 18 distinct light points pass exact independent expectations.
// - `--verify-file <json>`: validate a pre-recorded scale JSON (used by fault-injection tests).

const BUDGET_KIB = 1536 * 1024
const MAX_FINDINGS = 2000
const bridgePath = resolve('_build/js/release/build/cmd/bridge/bridge.js')

export function verifyLightScalePayload(payload) {
  const results = payload?.results
  if (!Array.isArray(results)) return {ok: false, reason: 'missing_results_array'}
  const seen = new Set()
  const failures = []
  const expModes = ['b1', 'b2']
  const expRows = [1000, 10000, 50000]
  const expDups = [0, 5, 20]
  const expectedTotal = expModes.length * expRows.length * expDups.length

  for (const x of results) {
    const key = `${x.mode}|${x.rows}|${x.dup_pct}`
    if (seen.has(key)) { failures.push(`duplicate_point:${key}`); continue }
    seen.add(key)
    const n = x.rows, d = x.dup_pct
    if (x.status !== 'ok') { failures.push(`non_ok:${key}:${x.status}`); continue }
    if (!Number.isFinite(x.maxRSS_KiB) || x.maxRSS_KiB > BUDGET_KIB) failures.push(`over_budget:${key}:${x.maxRSS_KiB}`)
    const expP0 = d === 0 ? 0 : d * (2 * (n / 100) - 1)
    const expDupCall = d === 0 ? 0 : d * ((n / 100) - 1)
    const expUnverif = d === 0 ? 0 : d * (n / 100)
    const expVerdict = d === 0 ? 'GO' : 'HOLD'
    const expFindings = Math.min(expP0, MAX_FINDINGS)
    if (x.total_calls !== n) failures.push(`total_calls:${key}:${x.total_calls}!=${n}`)
    if (x.verdict !== expVerdict) failures.push(`verdict:${key}:${x.verdict}!=${expVerdict}`)
    if (x.p0_count !== expP0) failures.push(`p0_count:${key}:${x.p0_count}!=${expP0}`)
    if (x.dup_call_p0 !== expDupCall) failures.push(`dup_call_p0:${key}:${x.dup_call_p0}!=${expDupCall}`)
    if (x.unverifiable_citations !== expUnverif) failures.push(`unverifiable_citations:${key}:${x.unverifiable_citations}!=${expUnverif}`)
    if (x.findings_returned !== expFindings) failures.push(`findings_returned:${key}:${x.findings_returned}!=${expFindings}`)
    if (x.citation_conserved !== true) failures.push(`citation_not_conserved:${key}`)
  }
  for (const m of expModes) {
    for (const r of expRows) {
      for (const d of expDups) {
        const key = `${m}|${r}|${d}`
        if (!seen.has(key)) failures.push(`missing_point:${key}`)
      }
    }
  }
  if (seen.size !== expectedTotal) failures.push(`point_count:${seen.size}!=${expectedTotal}`)
  return {ok: failures.length === 0, points_checked: seen.size, expected_points: expectedTotal, failures}
}

function makeLightRow(i, dupRate) {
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

function makeTs(baseSec) {
  return new Date(Date.UTC(2026, 11, 29, 0, 0, 0) + baseSec * 1000).toISOString()
}

function makeMulti6Row(i, dupRate) {
  const base = i * 30
  const isDup = dupRate > 0 && ((i % 100) < dupRate)
  const cidOk = isDup ? `dup_ok_${i % 20}` : `c_${i}_ok`
  const cidP1 = `c_${i}_p1`, cidP2 = `c_${i}_p2`, cidFail = `c_${i}_fail`, cidRetry = `c_${i}_retry`, cidAsync = `c_${i}_async`
  return JSON.stringify({
    id: `m6_${i}`, overall_status: 'success', unresolved_items: [],
    referenced_call_ids: [cidOk, cidP1, cidP2, cidRetry, cidAsync],
    turns: [
      {turn_index: 1, role: 'user', timestamp: makeTs(base), content: 'Fetch and compare synthetic docs.'},
      {
        turn_index: 2, role: 'assistant', timestamp: makeTs(base + 6),
        content: 'Fetched primary docs and queued async task.',
        citations: [{claim_id: `cl_${i}_1`, call_ids: [cidOk, cidP1, cidP2], role: 'supporting'}],
        tool_calls: [
          {call_id: cidOk, tool_name: 'http_fetch', url: `https://a.invalid/${i}`, status: 'success', started_at: makeTs(base + 1), finished_at: makeTs(base + 2), http_status: 200, content: 'Synthetic primary document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
          {call_id: cidP1, tool_name: 'http_fetch', url: `https://b.invalid/${i}`, status: 'success', parallel_group: 'pg1', started_at: makeTs(base + 2), finished_at: makeTs(base + 5), http_status: 200, content: 'Synthetic parallel document one exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
          {call_id: cidP2, tool_name: 'http_fetch', url: `https://c.invalid/${i}`, status: 'success', parallel_group: 'pg1', started_at: makeTs(base + 3), finished_at: makeTs(base + 4), http_status: 200, content: 'Synthetic parallel document two exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
          {call_id: cidAsync, tool_name: 'bg_worker', url: `https://jobs.invalid/${i}`, status: 'success', execution_mode: 'async', started_at: makeTs(base + 2), finished_at: makeTs(base + 10), delivered_at: makeTs(base + 11), http_status: 200, content: 'Synthetic async worker result payload exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
        ],
      },
      {turn_index: 3, role: 'user', timestamp: makeTs(base + 12), content: 'Check retry and async result.'},
      {
        turn_index: 4, role: 'assistant', timestamp: makeTs(base + 20),
        content: 'Verified recovered retry and async result alongside earlier doc.',
        citations: [{claim_id: `cl_${i}_2`, call_ids: [cidOk, cidRetry, cidAsync], role: 'supporting'}],
        tool_calls: [
          {call_id: cidFail, tool_name: 'http_fetch', url: `https://d.invalid/${i}`, status: 'failed', started_at: makeTs(base + 13), finished_at: makeTs(base + 14), http_status: 503, content: '', error_snippet: '503 Temporary Upstream'},
          {call_id: cidRetry, tool_name: 'http_fetch', url: `https://d.invalid/${i}`, retry_of: cidFail, status: 'success', started_at: makeTs(base + 15), finished_at: makeTs(base + 18), http_status: 200, content: 'Synthetic recovered retry document body exceeding sixty-four UTF-8 bytes cleanly for benchmark.'},
        ],
      },
    ],
  })
}

async function worker(mode, profile, rows, dupRate, filePath) {
  const m = await import(pathToFileURL(bridgePath))
  const t0 = performance.now()
  let out = ''
  let rssAfterLastChunk = 0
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
        console.log(JSON.stringify({mode, profile, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS}))
        return
      }
    }
    const rem = pending + dec.decode()
    if (rem) { const e = m.stream_feed(h, rem); if (e !== '') throw new Error(e) }
    rssAfterLastChunk = process.resourceUsage().maxRSS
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
    if (!await pass(m.b2_feed_pass1)) { m.b2_abort(h); console.log(JSON.stringify({mode, profile, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS})); return }
    const eb = m.b2_begin_pass2(h)
    if (eb !== '') throw new Error(eb)
    if (!await pass(m.b2_feed_pass2)) { m.b2_abort(h); console.log(JSON.stringify({mode, profile, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS})); return }
    rssAfterLastChunk = process.resourceUsage().maxRSS
    out = m.b2_finish(h)
  }
  const rssAfterFinish = process.resourceUsage().maxRSS
  const rep = JSON.parse(out)
  const ms = performance.now() - t0
  const p = rep.provenance
  const dupCallP0 = rep.findings.filter(f => f.rule_id === 'R02-DUP-CALL-ID').length
  // Exact dup_call_p0 when truncated: derive from total_p0 - unverifiable_citations for light profile
  const effDupCallP0 = (rep.findings.length < rep.p0_count && profile === 'light')
    ? rep.p0_count - p.unverifiable_citations
    : dupCallP0
  const uniqueIds = profile === 'light'
    ? (dupRate === 0 ? rows : Math.round(rows * (1 - dupRate / 100)) + Math.min(20, Math.round(rows * dupRate / 100)))
    : (dupRate === 0 ? rows * 6 : rows * 5 + Math.round(rows * (1 - dupRate / 100)) + Math.min(20, Math.round(rows * dupRate / 100)))
  console.log(JSON.stringify({
    mode, profile, rows, dup_pct: dupRate, status: 'ok',
    total_calls: rep.total_calls,
    unique_ids_expected: uniqueIds,
    dup_call_p0: effDupCallP0,
    unverifiable_citations: p.unverifiable_citations,
    p0_count: rep.p0_count,
    findings_returned: rep.findings.length,
    citation_conserved: (p.verified_citations + p.failed_citations + p.unverifiable_citations) === p.total_citations,
    verdict: rep.verdict,
    ms: Number(ms.toFixed(2)),
    rss_after_last_chunk_KiB: rssAfterLastChunk,
    rss_after_finish_KiB: rssAfterFinish,
    maxRSS_KiB: process.resourceUsage().maxRSS,
  }))
}

const isMain = process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))
if (isMain) {
  const args = process.argv.slice(2)
  if (args[0] === '--worker') {
    await worker(args[1], args[2], Number(args[3]), Number(args[4]), args[5])
  } else {
    let outPath = '_build/bench/scale-curve.json'
    let verify = false
    let verifyFile = null
    let profile = 'light'
    let rowsList = null
    let dupsList = [0, 5, 20]
    for (let i = 0; i < args.length; i++) {
      const a = args[i]
      if (a === '--out') outPath = args[++i]
      else if (a === '--verify') verify = true
      else if (a === '--verify-file') verifyFile = args[++i]
      else if (a === '--profile') profile = args[++i]
      else if (a === '--rows') rowsList = args[++i].split(',').map(Number)
      else if (a === '--dups') dupsList = args[++i].split(',').map(Number)
      else throw new Error(`unknown flag: ${a}`)
    }
    if (verifyFile) {
      const res = verifyLightScalePayload(JSON.parse(readFileSync(verifyFile, 'utf8')))
      console.log(JSON.stringify(res, null, 2))
      process.exit(res.ok ? 0 : 1)
    }
    if (!rowsList) rowsList = profile === 'light' ? [1000, 10000, 50000] : [1000, 10000]
    const dir = mkdtempSync(join(os.tmpdir(), 'tl-scale-'))
    try {
      const results = []
      for (const rows of rowsList) {
        for (const dupRate of dupsList) {
          const f = join(dir, `r_${profile}_${rows}_${dupRate}.jsonl`)
          const lines = new Array(rows)
          for (let i = 0; i < rows; i++) lines[i] = profile === 'light' ? makeLightRow(i, dupRate) : makeMulti6Row(i, dupRate)
          const data = lines.join('\n')
          writeFileSync(f, data, 'utf8')
          const bytes = Buffer.byteLength(data, 'utf8')
          for (const mode of ['b1', 'b2']) {
            const p = spawnSync(process.execPath, [process.argv[1], '--worker', mode, profile, String(rows), String(dupRate), f], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
            if (p.status !== 0) {
              results.push({mode, profile, rows, dup_pct: dupRate, bytes, status: 'error', error: (p.stderr || '').slice(0, 200)})
            } else {
              results.push({bytes, ...JSON.parse(p.stdout.trim())})
            }
          }
          rmSync(f, {force: true})
        }
      }
      const payload = {
        env: {platform: os.platform(), arch: os.arch(), node: process.version},
        profile,
        calls_per_row: profile === 'light' ? 1 : 6,
        memory_budget_KiB: BUDGET_KIB,
        max_findings_default: MAX_FINDINGS,
        results,
      }
      mkdirSync(dirname(outPath), {recursive: true})
      writeFileSync(outPath, JSON.stringify(payload, null, 2) + '\n', 'utf8')
      let gate = null
      if (verify && profile === 'light') {
        gate = verifyLightScalePayload(payload)
        console.log(JSON.stringify({ok: gate.ok, out: outPath, gate}))
        if (!gate.ok) process.exit(1)
      } else {
        console.log(JSON.stringify({ok: results.every(r => r.status === 'ok'), out: outPath, points: results.length}))
        if (!results.every(r => r.status === 'ok')) process.exit(1)
      }
    } finally {
      rmSync(dir, {recursive: true, force: true})
    }
  }
}

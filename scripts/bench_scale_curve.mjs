import {spawnSync} from 'node:child_process'
import {createReadStream, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import os from 'node:os'
import {dirname, join, resolve} from 'node:path'
import {performance} from 'node:perf_hooks'
import {fileURLToPath, pathToFileURL} from 'node:url'

// Scale & resource curve benchmark + independent-oracle verifiable gate (`scripts/bench_scale_curve.mjs`).
// - Default `--api publishable` (strict publishable API); supports `--api compat` explicitly.
// - Independent oracle enumerates actual generated `call_id` multiset and citation references
//   (works for ANY row count, including non-multiples of 100 — zero hardcoded `i%20` formula assumptions!).
// - Reads pre-truncation `dup_call_p0.observed_total` directly from `rep.rule_counts['R02-DUP-CALL-ID']`
//   and separates `{observed_total, returned, truncated, expected}`.
// - Default output path: `_build/bench/scale-curve.json` (NEVER dirties `docs/`).

const BUDGET_KIB = 1536 * 1024
const MAX_FINDINGS = 2000
const bridgePath = resolve('_build/js/release/build/cmd/bridge/bridge.js')

export function makeLightRow(i, dupRate) {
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

export function makeMulti6Row(i, dupRate) {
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

export function computeOracle(profile, rows, dupRate) {
  const gen = profile === 'light' ? makeLightRow : makeMulti6Row
  const counts = new Map()
  const refs = []
  let totalCalls = 0
  for (let i = 0; i < rows; i++) {
    const t = JSON.parse(gen(i, dupRate))
    for (const turn of t.turns) {
      for (const c of turn.tool_calls ?? []) {
        totalCalls++
        counts.set(c.call_id, (counts.get(c.call_id) ?? 0) + 1)
      }
      for (const c of turn.citations ?? []) refs.push(...c.call_ids)
    }
  }
  const uniqueIds = counts.size
  let dupCallP0 = 0
  for (const n of counts.values()) if (n > 1) dupCallP0 += (n - 1)
  const unverifiableCitations = refs.filter(id => (counts.get(id) ?? 0) > 1).length
  const p0Count = dupCallP0 + unverifiableCitations
  return {total_calls: totalCalls, unique_ids: uniqueIds, dup_call_p0: dupCallP0, unverifiable_citations: unverifiableCitations, p0_count: p0Count, verdict: p0Count > 0 ? 'HOLD' : 'GO'}
}

export function computeOracleFromFile(filePath) {
  const counts = new Map()
  const refs = []
  let totalCalls = 0
  const text = readFileSync(filePath, 'utf8')
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim()
    if (!trimmed) continue
    const t = JSON.parse(trimmed)
    for (const turn of t.turns) {
      for (const c of turn.tool_calls ?? []) {
        totalCalls++
        counts.set(c.call_id, (counts.get(c.call_id) ?? 0) + 1)
      }
      for (const c of turn.citations ?? []) refs.push(...c.call_ids)
    }
  }
  const uniqueIds = counts.size
  let dupCallP0 = 0
  for (const n of counts.values()) if (n > 1) dupCallP0 += (n - 1)
  const unverifiableCitations = refs.filter(id => (counts.get(id) ?? 0) > 1).length
  const p0Count = dupCallP0 + unverifiableCitations
  return {total_calls: totalCalls, unique_ids: uniqueIds, dup_call_p0: dupCallP0, unverifiable_citations: unverifiableCitations, p0_count: p0Count, verdict: p0Count > 0 ? 'HOLD' : 'GO'}
}

function isNonnegSafeInt(v) {
  return typeof v === 'number' && Number.isSafeInteger(v) && v >= 0
}
function isPosSafeInt(v) {
  return typeof v === 'number' && Number.isSafeInteger(v) && v > 0
}
function expectedApiFn(mode, api) {
  if (mode === 'b1') return api === 'publishable' ? 'stream_begin_publishable' : 'stream_begin'
  if (mode === 'b2') return api === 'publishable' ? 'b2_begin_publishable' : 'b2_begin'
  return ''
}

export function verifyScalePayload(payload, expectedProfile = 'light', expectedRowsList = null, expectedDupsList = [0, 5, 20]) {
  if (payload?.profile !== expectedProfile) return {ok: false, reason: `profile_mismatch:${payload?.profile}!=${expectedProfile}`}
  const expApi = payload?.api
  if (expApi !== 'publishable' && expApi !== 'compat') return {ok: false, reason: `invalid_payload_api:${expApi}`}
  const expCallsPerRow = expectedProfile === 'light' ? 1 : 6
  if (payload?.calls_per_row !== expCallsPerRow) return {ok: false, reason: `calls_per_row_mismatch:${payload?.calls_per_row}!=${expCallsPerRow}`}
  const results = payload?.results
  if (!Array.isArray(results)) return {ok: false, reason: 'missing_results_array'}
  const expRows = expectedRowsList ?? (expectedProfile === 'light' ? [1000, 10000, 50000] : [1000, 10000])
  const expModes = ['b1', 'b2']
  const expectedTotal = expModes.length * expRows.length * expectedDupsList.length
  const seen = new Set()
  const failures = []

  for (const x of results) {
    if (!x || typeof x !== 'object') { failures.push('non_object_result'); continue }
    if (x.profile !== expectedProfile) { failures.push(`wrong_row_profile:${x.mode}|${x.rows}|${x.dup_pct}`); continue }
    const key = `${x.mode}|${x.rows}|${x.dup_pct}`
    if (seen.has(key)) { failures.push(`duplicate_point:${key}`); continue }
    seen.add(key)
    if (x.status !== 'ok') { failures.push(`non_ok:${key}:${x.status}`); continue }
    if (x.api !== expApi) failures.push(`api_mismatch:${key}:${x.api}!=${expApi}`)
    const expFn = expectedApiFn(x.mode, expApi)
    if (x.api_fn !== expFn) failures.push(`api_fn_mismatch:${key}:${x.api_fn}!=${expFn}`)
    if (typeof x.ms !== 'number' || !Number.isFinite(x.ms) || x.ms <= 0) failures.push(`invalid_ms:${key}:${x.ms}`)
    if (!isPosSafeInt(x.maxRSS_KiB) || x.maxRSS_KiB > BUDGET_KIB) failures.push(`invalid_or_over_budget_rss:${key}:${x.maxRSS_KiB}`)
    for (const rk of ['rss_after_last_chunk_KiB', 'rss_after_finish_KiB']) {
      if (rk in x && (!isPosSafeInt(x[rk]) || x[rk] > BUDGET_KIB)) failures.push(`invalid_${rk}:${key}:${x[rk]}`)
    }
    const oracle = computeOracle(expectedProfile, x.rows, x.dup_pct)
    if (!isNonnegSafeInt(x.total_calls) || x.total_calls !== oracle.total_calls) failures.push(`total_calls:${key}:${x.total_calls}!=${oracle.total_calls}`)
    if (!isNonnegSafeInt(x.unique_ids_expected) || x.unique_ids_expected !== oracle.unique_ids) failures.push(`unique_ids:${key}:${x.unique_ids_expected}!=${oracle.unique_ids}`)
    if (x.verdict !== oracle.verdict) failures.push(`verdict:${key}:${x.verdict}!=${oracle.verdict}`)
    if (!isNonnegSafeInt(x.p0_count) || x.p0_count !== oracle.p0_count) failures.push(`p0_count:${key}:${x.p0_count}!=${oracle.p0_count}`)
    if (!x.dup_call_p0 || typeof x.dup_call_p0 !== 'object') { failures.push(`dup_call_p0_shape:${key}`); continue }
    const d = x.dup_call_p0
    if (!isNonnegSafeInt(d.observed_total) || !isNonnegSafeInt(d.returned) || !isNonnegSafeInt(d.truncated) || !isNonnegSafeInt(d.expected)) {
      failures.push(`dup_call_p0_invalid_int:${key}`)
      continue
    }
    if (d.observed_total !== oracle.dup_call_p0) failures.push(`dup_observed:${key}:${d.observed_total}!=${oracle.dup_call_p0}`)
    if (d.expected !== oracle.dup_call_p0) failures.push(`dup_expected:${key}:${d.expected}!=${oracle.dup_call_p0}`)
    if (d.observed_total !== d.returned + d.truncated) failures.push(`dup_trunc_sum:${key}`)
    if (!isNonnegSafeInt(x.findings_returned)) failures.push(`invalid_findings_returned:${key}`)
    const expFindings = Math.min(oracle.p0_count, MAX_FINDINGS)
    if (x.findings_returned !== expFindings) failures.push(`findings_returned:${key}:${x.findings_returned}!=${expFindings}`)
    if (d.returned > x.findings_returned || x.findings_returned > MAX_FINDINGS) failures.push(`dup_returned_over_limit:${key}`)
    const expTruncTotal = Math.max(0, oracle.p0_count - MAX_FINDINGS)
    if (!isNonnegSafeInt(x.truncated_findings) || x.truncated_findings !== expTruncTotal) {
      failures.push(`truncated_findings:${key}:${x.truncated_findings}!=${expTruncTotal}`)
    }
    if (isNonnegSafeInt(x.truncated_findings) && d.truncated > x.truncated_findings) {
      failures.push(`dup_trunc_exceeds_total:${key}:${d.truncated}>${x.truncated_findings}`)
    }
    if (!isNonnegSafeInt(x.unverifiable_citations) || x.unverifiable_citations !== oracle.unverifiable_citations) {
      failures.push(`unverif:${key}:${x.unverifiable_citations}!=${oracle.unverifiable_citations}`)
    }
    if (x.citation_conserved !== true) failures.push(`citation_not_conserved:${key}`)
  }
  for (const m of expModes) {
    for (const r of expRows) {
      for (const d of expectedDupsList) {
        const key = `${m}|${r}|${d}`
        if (!seen.has(key)) failures.push(`missing_point:${key}`)
      }
    }
  }
  if (seen.size !== expectedTotal) failures.push(`point_count:${seen.size}!=${expectedTotal}`)
  return {ok: failures.length === 0, profile: expectedProfile, points_checked: seen.size, expected_points: expectedTotal, failures}
}

export function verifyLightScalePayload(payload) {
  return verifyScalePayload(payload, 'light', [1000, 10000, 50000], [0, 5, 20])
}

async function worker(mode, api, profile, rows, dupRate, filePath) {
  const m = await import(pathToFileURL(bridgePath))
  const rssAfterLoad = process.resourceUsage().maxRSS
  const isPub = api === 'publishable'
  const t0 = performance.now()
  let out = ''
  let rssAfterLastChunk = 0
  let apiFn = ''
  if (mode === 'b1') {
    apiFn = isPub ? 'stream_begin_publishable' : 'stream_begin'
    const h = isPub ? m.stream_begin_publishable() : m.stream_begin(true)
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
        console.log(JSON.stringify({mode, api, api_fn: apiFn, profile, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS}))
        return
      }
    }
    const rem = pending + dec.decode()
    if (rem) { const e = m.stream_feed(h, rem); if (e !== '') throw new Error(e) }
    rssAfterLastChunk = process.resourceUsage().maxRSS
    out = m.stream_finish(h)
  } else {
    apiFn = isPub ? 'b2_begin_publishable' : 'b2_begin'
    const h = isPub ? m.b2_begin_publishable() : m.b2_begin(true)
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
    if (!await pass(m.b2_feed_pass1)) { m.b2_abort(h); console.log(JSON.stringify({mode, api, api_fn: apiFn, profile, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS})); return }
    const eb = m.b2_begin_pass2(h)
    if (eb !== '') throw new Error(eb)
    if (!await pass(m.b2_feed_pass2)) { m.b2_abort(h); console.log(JSON.stringify({mode, api, api_fn: apiFn, profile, rows, dup_pct: dupRate, status: 'stopped_budget', maxRSS_KiB: process.resourceUsage().maxRSS})); return }
    rssAfterLastChunk = process.resourceUsage().maxRSS
    out = m.b2_finish(h)
  }
  const rssAfterFinish = process.resourceUsage().maxRSS
  const rep = JSON.parse(out)
  const ms = performance.now() - t0
  const rssAfterJsonParse = process.resourceUsage().maxRSS
  const p = rep.provenance
  const observedDup = rep.rule_counts?.['R02-DUP-CALL-ID'] ?? 0
  const returnedDup = rep.findings.filter(f => f.rule_id === 'R02-DUP-CALL-ID').length
  // Oracle is intentionally computed in the PARENT process from the actual generated file,
  // keeping worker timing and RSS high-watermarks strictly free of oracle allocations!
  console.log(JSON.stringify({
    mode, api, api_fn: apiFn, profile, rows, dup_pct: dupRate, status: 'ok',
    total_calls: rep.total_calls,
    dup_call_p0: {
      observed_total: observedDup,
      returned: returnedDup,
      truncated: observedDup - returnedDup,
    },
    unverifiable_citations: p.unverifiable_citations,
    p0_count: rep.p0_count,
    findings_returned: rep.findings.length,
    truncated_findings: rep.truncated_findings ?? 0,
    citation_conserved: (p.verified_citations + p.failed_citations + p.unverifiable_citations) === p.total_citations,
    verdict: rep.verdict,
    ms: Number(ms.toFixed(2)),
    rss_after_load_KiB: rssAfterLoad,
    rss_after_last_chunk_KiB: rssAfterLastChunk,
    rss_after_finish_KiB: rssAfterFinish,
    rss_after_json_parse_KiB: rssAfterJsonParse,
    maxRSS_KiB: process.resourceUsage().maxRSS,
  }))
}

const isMain = process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))
if (isMain) {
  const args = process.argv.slice(2)
  if (args[0] === '--worker') {
    await worker(args[1], args[2], args[3], Number(args[4]), Number(args[5]), args[6])
  } else {
    let outPath = '_build/bench/scale-curve.json'
    let verify = false
    let verifyFile = null
    let profile = 'light'
    let api = 'publishable'
    let rowsList = null
    let dupsList = [0, 5, 20]
    for (let i = 0; i < args.length; i++) {
      const a = args[i]
      if (a === '--out') outPath = args[++i]
      else if (a === '--verify') verify = true
      else if (a === '--verify-file') verifyFile = args[++i]
      else if (a === '--profile') profile = args[++i]
      else if (a === '--api') api = args[++i]
      else if (a === '--rows') rowsList = args[++i].split(',').map(Number)
      else if (a === '--dups') dupsList = args[++i].split(',').map(Number)
      else throw new Error(`unknown flag: ${a}`)
    }
    if (api !== 'publishable' && api !== 'compat') throw new Error(`invalid --api: ${api}`)
    if (verifyFile) {
      const data = JSON.parse(readFileSync(verifyFile, 'utf8'))
      const res = verifyScalePayload(data, data.profile ?? profile)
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
          const oracle = computeOracleFromFile(f)
          for (const mode of ['b1', 'b2']) {
            const p = spawnSync(process.execPath, [process.argv[1], '--worker', mode, api, profile, String(rows), String(dupRate), f], {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
            if (p.status !== 0) {
              results.push({mode, api, profile, rows, dup_pct: dupRate, bytes, status: 'error', error: (p.stderr || '').slice(0, 200)})
            } else {
              const w = JSON.parse(p.stdout.trim())
              w.unique_ids_expected = oracle.unique_ids
              w.dup_call_p0.expected = oracle.dup_call_p0
              results.push({bytes, ...w})
            }
          }
          rmSync(f, {force: true})
        }
      }
      const payload = {
        env: {platform: os.platform(), arch: os.arch(), node: process.version},
        api,
        profile,
        calls_per_row: profile === 'light' ? 1 : 6,
        memory_budget_KiB: BUDGET_KIB,
        max_findings_default: MAX_FINDINGS,
        rss_watermark_note: 'RSS high-watermarks (maxRSS_KiB) are monotonically non-decreasing peak values; NEVER subtract two maxRSS values to estimate net live memory delta.',
        results,
      }
      mkdirSync(dirname(outPath), {recursive: true})
      writeFileSync(outPath, JSON.stringify(payload, null, 2) + '\n', 'utf8')
      if (verify) {
        const gate = verifyScalePayload(payload, profile, rowsList, dupsList)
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

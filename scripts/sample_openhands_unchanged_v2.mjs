import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {setDefaultResultOrder} from 'node:dns'
import {existsSync, readFileSync, writeFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

setDefaultResultOrder('ipv4first')

// Deterministic v2 full-coverage anonymous sampler for 120 unchanged OpenHands leaf strings
// (60 per window across frozen `0..31` and `32..63`).
// - NEVER modifies or overwrites frozen v1 (`docs/openhands-negative-sample-120.csv`).
// - Allocation rule per window (quota=60):
//     1. Every non-empty stratum gets floor `min(stratum_n, 2)` (at least 1; >=2 if capacity >=2).
//     2. Remaining quota distributed by proportional largest-remainder capped by stratum capacity.
// - Writes ONLY anonymous coordinates + exact rational inclusion probability (`num`/`den`),
//   field-count & UTF-8 byte coverage comparison vs v1, seed, version, and blank reviewer columns.
// - ZERO raw text, ZERO snippets, ZERO content hashes persisted.

const manifest = JSON.parse(readFileSync('docs/openhands-review-manifest.json', 'utf8'))
const v1Manifest = JSON.parse(readFileSync('docs/openhands-negative-manifest.json', 'utf8'))
const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const {redact} = await import(pathToFileURL(existsSync(relBridge) ? relBridge : dbgBridge))

const bucketOf = bytes => bytes < 1024 ? '<1KiB' : bytes < 16384 ? '1..16KiB' : bytes < 163840 ? '16..160KiB' : '>160KiB'
const hashKey = (win, leaf) => createHash('sha256').update(`neg_sample_v2:${win}:${leaf}`).digest('hex')

function sortKeys(v) {
  if (Array.isArray(v)) return v.map(sortKeys)
  if (v && typeof v === 'object') {
    return Object.fromEntries(Object.keys(v).sort().map(k => [k, sortKeys(v[k])]))
  }
  return v
}

function allocateV2(strataList, totalQuota) {
  const alloc = new Map(strataList.map(s => [s.key, 0]))
  let remaining = totalQuota
  const floorNotes = []

  // Step 1: floor min(stratum_n, 2) for every non-empty stratum
  for (const s of strataList) {
    const floor = Math.min(s.items.length, 2, remaining)
    alloc.set(s.key, floor)
    remaining -= floor
    floorNotes.push({stratum: s.key, stratum_n: s.items.length, floor})
  }

  // Step 2: proportional largest-remainder on remaining capacity
  while (remaining > 0) {
    const active = strataList.filter(s => alloc.get(s.key) < s.items.length)
    if (active.length === 0) break
    const activeRemPop = active.reduce((acc, s) => acc + (s.items.length - alloc.get(s.key)), 0)
    let added = 0
    const remainders = []
    for (const s of active) {
      const cap = s.items.length - alloc.get(s.key)
      const exact = (remaining * cap) / activeRemPop
      const take = Math.min(cap, Math.floor(exact))
      if (take > 0) {
        alloc.set(s.key, alloc.get(s.key) + take)
        added += take
      }
      if (alloc.get(s.key) < s.items.length) {
        remainders.push({key: s.key, rem: exact - Math.floor(exact), cap: s.items.length - alloc.get(s.key)})
      }
    }
    remaining -= added
    if (remaining > 0 && remainders.length > 0) {
      remainders.sort((a, b) => b.rem - a.rem || a.key.localeCompare(b.key))
      let progressed = false
      for (const r of remainders) {
        if (remaining <= 0) break
        const s = strataList.find(x => x.key === r.key)
        if (alloc.get(r.key) < s.items.length) {
          alloc.set(r.key, alloc.get(r.key) + 1)
          remaining--
          progressed = true
        }
      }
      if (!progressed) break
    } else if (added === 0) {
      break
    }
  }
  return {alloc, floorNotes}
}

const allSamples = []
const windowReports = {}

for (const winKey of ['0..31', '32..63']) {
  const win = manifest.windows[winKey]
  const url = `https://datasets-server.huggingface.co/rows?dataset=OpenHands%2Fopenhands-feedback&config=default&split=train&offset=${win.offset}&length=${win.length}`
  let rev = null
  let body = null
  try {
    const resp = await fetch(url, {signal: AbortSignal.timeout(30000)})
    if (!resp.ok) throw new Error(`HTTP ${resp.status} fetching window ${winKey}`)
    rev = resp.headers.get('x-revision')
    body = await resp.json()
  } catch (err) {
    const cr = spawnSync('curl.exe', ['-sS', '-D', '-', '--max-time', '90', url], {maxBuffer: 128 * 1024 * 1024, encoding: 'utf8'})
    if (cr.error || cr.status !== 0) throw err
    const sep = cr.stdout.includes('\r\n\r\n') ? '\r\n\r\n' : '\n\n'
    const splitIdx = cr.stdout.indexOf(sep)
    if (splitIdx === -1) throw err
    const rawHeaders = cr.stdout.slice(0, splitIdx)
    const rawJson = cr.stdout.slice(splitIdx + sep.length)
    for (const line of rawHeaders.split(/\r?\n/)) {
      const m = line.match(/^x-revision:\s*(\S+)/i)
      if (m) rev = m[1]
    }
    body = JSON.parse(rawJson)
  }
  if (rev !== manifest.revision) {
    throw new Error(`Revision drift on ${winKey}: expected ${manifest.revision}, got ${rev}`)
  }
  const rows = body.rows ?? []
  const publicRows = []
  for (const item of rows) {
    const r = item.row ?? {}
    if (r.permissions !== 'public' || (item.truncated_cells && item.truncated_cells.length > 0)) continue
    publicRows.push(r)
  }
  const canonical = JSON.stringify(sortKeys(publicRows))
  const digest = createHash('sha256').update(Buffer.from(canonical, 'utf8')).digest('hex')
  if (digest !== win.canonical_sha256) {
    throw new Error(`Canonical SHA-256 mismatch on ${winKey}: expected ${win.canonical_sha256}, got ${digest}`)
  }
  // Walk strictly over parsed canonical JSON so JS & Python key ordering match identically!
  const canonicalRows = JSON.parse(canonical)

  let leafIdx = 0
  let unchangedCount = 0
  let unchangedUtf8Bytes = 0
  const strataMap = new Map()
  const walk = (x, field) => {
    if (typeof x === 'string' && x) {
      leafIdx++
      if (redact(x) === x) {
        unchangedCount++
        const bytes = Buffer.byteLength(x, 'utf8')
        unchangedUtf8Bytes += bytes
        const lb = bucketOf(bytes)
        const sk = `${field}|${lb}`
        if (!strataMap.has(sk)) strataMap.set(sk, {key: sk, field, length_bucket: lb, items: [], total_bytes: 0})
        const st = strataMap.get(sk)
        st.items.push({leaf: leafIdx, bytes})
        st.total_bytes += bytes
      }
    } else if (Array.isArray(x)) {
      for (const v of x) walk(v, field)
    } else if (x && typeof x === 'object') {
      for (const v of Object.values(x)) walk(v, field)
    }
  }
  for (const row of canonicalRows) {
    for (const ev of row.trajectory ?? []) {
      for (const fk of ['content', 'message', 'extras']) walk(ev[fk], fk)
    }
  }

  const strataList = [...strataMap.values()].sort((a, b) => a.key.localeCompare(b.key))
  const {alloc} = allocateV2(strataList, 60)

  const v1StrataMap = new Map((v1Manifest.windows[winKey].strata ?? []).map(s => [`${s.field}|${s.length_bucket}`, s]))
  const stratumStats = []
  let pickedTotal = 0
  let v2CoveredBytes = 0
  let v1CoveredBytes = 0
  let zeroStrataV2 = 0
  let zeroStrataV1 = 0

  for (const s of strataList) {
    const k = alloc.get(s.key)
    const v1k = v1StrataMap.get(s.key)?.sample_n ?? 0
    if (k === 0) zeroStrataV2++
    if (v1k === 0) zeroStrataV1++
    const prob = Number((k / s.items.length).toFixed(6))
    const chosen = [...s.items].sort((a, b) => hashKey(winKey, a.leaf).localeCompare(hashKey(winKey, b.leaf))).slice(0, k)
    const sampledBytes = chosen.reduce((acc, it) => acc + it.bytes, 0)
    if (k > 0) v2CoveredBytes += s.total_bytes
    if (v1k > 0) v1CoveredBytes += s.total_bytes
    stratumStats.push({
      field: s.field,
      length_bucket: s.length_bucket,
      stratum_n: s.items.length,
      stratum_utf8_bytes: s.total_bytes,
      sample_n: k,
      v1_sample_n: v1k,
      sampled_utf8_bytes: sampledBytes,
      inclusion_prob_num: k,
      inclusion_prob_den: s.items.length,
      inclusion_prob: prob,
    })
    for (const it of chosen) {
      allSamples.push({
        window: winKey, leaf: it.leaf, field: s.field, length_bucket: s.length_bucket,
        stratum_n: s.items.length, sample_n: k,
        inclusion_prob_num: k, inclusion_prob_den: s.items.length, inclusion_prob: prob,
      })
      pickedTotal++
    }
  }

  windowReports[winKey] = {
    canonical_sha256: digest,
    public_rows: publicRows.length,
    total_nonempty_leaves: leafIdx,
    unchanged_population: unchangedCount,
    unchanged_utf8_bytes: unchangedUtf8Bytes,
    sample_count: pickedTotal,
    strata_count: strataList.length,
    zero_sampled_strata_v1: zeroStrataV1,
    zero_sampled_strata_v2: zeroStrataV2,
    field_count_coverage_v1_pct: Number((((strataList.length - zeroStrataV1) / strataList.length) * 100).toFixed(2)),
    field_count_coverage_v2_pct: Number((((strataList.length - zeroStrataV2) / strataList.length) * 100).toFixed(2)),
    utf8_byte_strata_coverage_v1_pct: Number(((v1CoveredBytes / unchangedUtf8Bytes) * 100).toFixed(2)),
    utf8_byte_strata_coverage_v2_pct: Number(((v2CoveredBytes / unchangedUtf8Bytes) * 100).toFixed(2)),
    strata: stratumStats,
  }
}

const header = 'window,leaf,field,length_bucket,stratum_n,sample_n,inclusion_prob_num,inclusion_prob_den,inclusion_prob,reviewer_a,reviewer_b,final_label,reason_code'
const csvLines = [header, ...allSamples.map(r => [
  r.window, r.leaf, r.field, r.length_bucket, r.stratum_n, r.sample_n,
  r.inclusion_prob_num, r.inclusion_prob_den, r.inclusion_prob, '', '', '', '',
].join(','))]
writeFileSync('docs/openhands-negative-sample-v2-120.csv', csvLines.join('\n') + '\n', 'utf8')
writeFileSync('docs/openhands-negative-manifest-v2.json', JSON.stringify({
  schema_version: '2.0',
  kind: 'unchanged_field_negative_sample_v2',
  dataset: manifest.dataset,
  license: manifest.license,
  revision: manifest.revision,
  seed: 'neg_sample_v2:',
  allocation_method: 'floor_min_2_per_nonempty_stratum_then_proportional_largest_remainder',
  merge_policy: 'DO_NOT_SUM_V1_AND_V2 (separate sampling designs; v1 remains frozen)',
  total_negative_sample_items: allSamples.length,
  raw_data_stored: false,
  content_hashes_stored: false,
  human_confirmed_n: 0,
  formal_fn_rate: null,
  recall: null,
  windows: windowReports,
}, null, 2) + '\n', 'utf8')

console.log(JSON.stringify({
  ok: true,
  version: 'v2',
  total_negative_sample_items: allSamples.length,
  w0_zero_strata: windowReports['0..31'].zero_sampled_strata_v2,
  w32_zero_strata: windowReports['32..63'].zero_sampled_strata_v2,
  w0_byte_cov_v1_vs_v2: [windowReports['0..31'].utf8_byte_strata_coverage_v1_pct, windowReports['0..31'].utf8_byte_strata_coverage_v2_pct],
  w32_byte_cov_v1_vs_v2: [windowReports['32..63'].utf8_byte_strata_coverage_v1_pct, windowReports['32..63'].utf8_byte_strata_coverage_v2_pct],
  confirmed_n: 0,
  recall: null,
}))

import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {setDefaultResultOrder} from 'node:dns'
import {existsSync, readFileSync, writeFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

setDefaultResultOrder('ipv4first')

// Deterministic anonymous sampler for 120 unchanged OpenHands leaf strings (60 per window)
// across frozen windows `0..31` and `32..63`.
// - Verifies exact `x-revision` and `canonical_sha256` against `docs/openhands-review-manifest.json`.
// - All third-party content stays strictly in-memory; NEVER written to disk, git, or logs.
// - Writes ONLY anonymous coordinates (window, leaf, field, length_bucket, stratum_n, sample_n,
//   inclusion_prob, blank reviewer columns) — NO raw text, NO snippets, NO content hashes!

const manifest = JSON.parse(readFileSync('docs/openhands-review-manifest.json', 'utf8'))
const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const {redact} = await import(pathToFileURL(existsSync(relBridge) ? relBridge : dbgBridge))

const bucketOf = bytes => bytes < 1024 ? '<1KiB' : bytes < 16384 ? '1..16KiB' : bytes < 163840 ? '16..160KiB' : '>160KiB'
const hashKey = (win, leaf) => createHash('sha256').update(`neg_sample_v1:${win}:${leaf}`).digest('hex')

// Largest-remainder proportional allocation capped by stratum capacity, redistributing surplus.
function allocateProportional(strataList, totalQuota) {
  const totalPop = strataList.reduce((acc, s) => acc + s.items.length, 0)
  const alloc = new Map(strataList.map(s => [s.key, 0]))
  let remaining = Math.min(totalQuota, totalPop)
  const capped = new Set()
  const redistributionNotes = []

  while (remaining > 0) {
    const active = strataList.filter(s => !capped.has(s.key) && alloc.get(s.key) < s.items.length)
    if (active.length === 0) break
    const activePop = active.reduce((acc, s) => acc + s.items.length, 0)
    let added = 0
    const remainders = []
    for (const s of active) {
      const cap = s.items.length - alloc.get(s.key)
      const exact = (remaining * s.items.length) / activePop
      const take = Math.min(cap, Math.floor(exact))
      if (take > 0) {
        alloc.set(s.key, alloc.get(s.key) + take)
        added += take
      }
      if (alloc.get(s.key) >= s.items.length) {
        capped.add(s.key)
        redistributionNotes.push({stratum: s.key, capacity: s.items.length, allocated: alloc.get(s.key), note: 'capped_at_capacity'})
      } else {
        remainders.push({key: s.key, rem: exact - Math.floor(exact), cap: s.items.length - alloc.get(s.key)})
      }
    }
    remaining -= added
    if (remaining > 0 && remainders.length > 0) {
      remainders.sort((a, b) => b.rem - a.rem || a.key.localeCompare(b.key))
      let progressed = false
      for (const r of remainders) {
        if (remaining <= 0) break
        if (alloc.get(r.key) < strataList.find(x => x.key === r.key).items.length) {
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
  return {alloc, redistributionNotes}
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
  // Canonical Python-equivalent sorted compact JSON bytes for SHA-256 verification
  const sortKeys = v => Array.isArray(v) ? v.map(sortKeys) : (v && typeof v === 'object')
    ? Object.fromEntries(Object.keys(v).sort().map(k => [k, sortKeys(v[k])]))
    : v
  const canonical = JSON.stringify(sortKeys(publicRows))
  const digest = createHash('sha256').update(Buffer.from(canonical, 'utf8')).digest('hex')
  if (digest !== win.canonical_sha256) {
    throw new Error(`Canonical SHA-256 mismatch on ${winKey}: expected ${win.canonical_sha256}, got ${digest}`)
  }

  let leafIdx = 0
  let unchangedCount = 0
  const strataMap = new Map()
  const walk = (x, field) => {
    if (typeof x === 'string' && x) {
      leafIdx++
      if (redact(x) === x) {
        unchangedCount++
        const bytes = Buffer.byteLength(x, 'utf8')
        const lb = bucketOf(bytes)
        const sk = `${field}|${lb}`
        if (!strataMap.has(sk)) strataMap.set(sk, {key: sk, field, length_bucket: lb, items: []})
        strataMap.get(sk).items.push(leafIdx)
      }
    } else if (x && typeof x === 'object') {
      for (const v of Object.values(x)) walk(v, field)
    }
  }
  for (const row of publicRows) {
    for (const ev of row.trajectory ?? []) {
      for (const fk of ['content', 'message', 'extras']) walk(ev[fk], fk)
    }
  }

  const strataList = [...strataMap.values()].sort((a, b) => a.key.localeCompare(b.key))
  const {alloc, redistributionNotes} = allocateProportional(strataList, 60)
  const stratumStats = []
  let pickedTotal = 0
  for (const s of strataList) {
    const k = alloc.get(s.key)
    const prob = Number((k / s.items.length).toFixed(6))
    stratumStats.push({field: s.field, length_bucket: s.length_bucket, stratum_n: s.items.length, sample_n: k, inclusion_prob: prob})
    if (k === 0) continue
    const chosen = [...s.items].sort((a, b) => hashKey(winKey, a).localeCompare(hashKey(winKey, b))).slice(0, k)
    for (const lf of chosen) {
      allSamples.push({
        window: winKey, leaf: lf, field: s.field, length_bucket: s.length_bucket,
        stratum_n: s.items.length, sample_n: k, inclusion_prob: prob,
        reviewer_a: '', reviewer_b: '', final_label: '', reason_code: '',
      })
      pickedTotal++
    }
  }
  windowReports[winKey] = {
    canonical_sha256: digest,
    public_rows: publicRows.length,
    total_nonempty_leaves: leafIdx,
    unchanged_population: unchangedCount,
    sample_count: pickedTotal,
    redistribution_notes: redistributionNotes,
    strata: stratumStats,
  }
}

const header = 'window,leaf,field,length_bucket,stratum_n,sample_n,inclusion_prob,reviewer_a,reviewer_b,final_label,reason_code'
const csvLines = [header, ...allSamples.map(r => [r.window, r.leaf, r.field, r.length_bucket, r.stratum_n, r.sample_n, r.inclusion_prob, '', '', '', ''].join(','))]
writeFileSync('docs/openhands-negative-sample-120.csv', csvLines.join('\n') + '\n', 'utf8')
writeFileSync('docs/openhands-negative-manifest.json', JSON.stringify({
  schema_version: '1.0',
  kind: 'unchanged_field_negative_sample',
  dataset: manifest.dataset,
  license: manifest.license,
  revision: manifest.revision,
  seed: 'neg_sample_v1:',
  allocation_method: 'proportional_largest_remainder_with_capacity_redistribution',
  total_negative_sample_items: allSamples.length,
  raw_data_stored: false,
  content_hashes_stored: false,
  human_confirmed_n: 0,
  recall: null,
  windows: windowReports,
}, null, 2) + '\n', 'utf8')

console.log(JSON.stringify({ok: true, total_negative_sample_items: allSamples.length, w0: windowReports['0..31'].sample_count, w32: windowReports['32..63'].sample_count, confirmed_n: 0, recall: null}))

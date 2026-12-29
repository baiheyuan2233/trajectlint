import {createHash} from 'node:crypto'
import {existsSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Deterministic classification & stratified 61-item review-sheet generator for OpenHands.
// Outputs ZERO raw third-party text (only 1-based leaf index, field name, auto placeholder category, stratum_n, sample_n).
// Auto categories reflect newly added `[REDACTED_*]` placeholders, NOT human-confirmed labels.

const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const bridgePath = existsSync(relBridge) ? relBridge : dbgBridge
const {redact} = await import(pathToFileURL(bridgePath))
const rows = JSON.parse(readFileSync(0, 'utf8'))
const stats = {events: 0, scanned: 0, bytes: 0, changed: 0, rows_changed: 0, non_idempotent: 0, groups: {}, fields: {}, sample: []}
const strata = new Map()
const hash = k => createHash('sha256').update('review0:' + k).digest('hex')

function walk(x, k) {
  if (typeof x === 'string' && x) {
    stats.scanned++
    stats.bytes += Buffer.byteLength(x)
    const v = redact(x)
    if (v === x) return
    stats.changed++
    if (redact(v) !== v) stats.non_idempotent++
    const labels = ['PATH', 'EMAIL', 'IP', 'SECRET'].filter(
      l => v.split(`[REDACTED_${l}]`).length > x.split(`[REDACTED_${l}]`).length,
    )
    const cls = labels.join('+') || 'other'
    stats.groups[cls] = (stats.groups[cls] ?? 0) + 1
    stats.fields[k] = (stats.fields[k] ?? 0) + 1
    const group = `${k}-${cls}`
    if (!strata.has(group)) strata.set(group, [])
    strata.get(group).push({leaf: stats.scanned, field: k, category: cls})
  } else if (x && typeof x === 'object') {
    for (const t of Object.values(x)) walk(t, k)
  }
}

for (const row of rows) {
  const pre = stats.changed
  for (const event of row.trajectory) {
    stats.events++
    for (const k of ['content', 'message', 'extras']) walk(event[k], k)
  }
  if (stats.changed > pre) stats.rows_changed++
}

for (const xs of strata.values()) {
  const picked = xs.sort((a, b) => hash(a.leaf).localeCompare(hash(b.leaf))).slice(0, 6)
  for (const item of picked) {
    stats.sample.push({...item, stratum_n: xs.length, sample_n: Math.min(6, xs.length), label: null})
  }
}
console.log(JSON.stringify(stats))

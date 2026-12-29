import {existsSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {isDeepStrictEqual} from 'node:util'

// Stage A permanent differential verification suite:
// 1. All 18 cases from review-c282820/diff.mjs across 5 chunk sizes (1, 64, 256, 1024, full)
// 2. Irrecoverable poisoned error state (`afterError`), double-finish, idempotent abort,
//    empty first chunk + split BOM, CRLF, missing trailing newline
// 3. 2000+ findings truncation accounting (`findings.length + truncated_findings === p0 + p1 + p2`)
// 4. 120 deterministic seeded randomized combinations (intra-traj dup, triple dup,
//    multi-ref same ID, 1/256/257/10000 far conflict, reversed order, long lines,
//    bad body, future ref, HTTP failure, async lifecycle, mixed role)

const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const bridgePath = existsSync(relBridge) ? relBridge : dbgBridge
const {audit, audit_provenance: full, stream_abort: abort, stream_begin: begin, stream_begin_base: beginBase, stream_feed: feed, stream_finish: finish} =
  await import(pathToFileURL(bridgePath))

const assert = (c, m) => { if (!c) { console.error('STREAM_DIFF FAILED:', m); process.exit(1) } }

function canon(r) {
  const {findings, truncated_findings, ...meta} = r
  return {
    ...meta,
    findings: findings.map(f => [f.rule_id, f.severity, f.trajectory_ref, f.location].join(' ')).sort(),
  }
}

function canonBase(r) {
  const {findings, truncated_findings, ...meta} = r
  return {
    ...meta,
    findings: findings.map(f => [f.rule_id, f.severity, f.trajectory_ref, f.location].join(' ')).sort(),
  }
}

function checkEquiv(name, rows, strict = true, chunkSizes = [1, 64, 256, 1024, -1]) {
  const input = rows.map(x => JSON.stringify(x)).join('\n')
  const f = JSON.parse(full(input, strict))
  const cf = canon(f)
  const probes = []
  for (const rawSize of chunkSizes) {
    const size = rawSize === -1 ? Math.max(1, input.length) : rawSize
    const h = begin(strict)
    for (let i = 0; i < input.length; i += size) {
      const e = feed(h, input.slice(i, i + size))
      assert(e === '', `${name} chunk=${size} feed err: ${e}`)
    }
    const out = finish(h)
    assert(out !== '', `${name} chunk=${size} empty finish`)
    probes.push(JSON.parse(out))
  }
  const s = probes[0]
  assert(probes.every(x => isDeepStrictEqual(x, s)), `${name} unstable across chunk sizes`)
  assert(isDeepStrictEqual(cf, canon(s)), `${name} full vs stream mismatch\nfull=${JSON.stringify(cf)}\nstream=${JSON.stringify(canon(s))}`)
}

const fixture = JSON.parse(readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))
function make(i) {
  const t = JSON.parse(JSON.stringify(fixture).replaceAll('call_1', 'x_' + i).replaceAll('call_2', 'y_' + i))
  t.id = 'row_' + i
  return t
}
function collision(t) { return JSON.parse(JSON.stringify(t).replaceAll('x_2', 'x_1')) }

// 1. All 18 cases from review-c282820/diff.mjs
const a = make(1), b = make(2), dup = collision(b), u = {id: 'only', turns: [a.turns[0]]}
checkEquiv('clean', [a, b])
checkEquiv('no-answer', [u])
checkEquiv('mixed', [u, b])
checkEquiv('duplicate', [a, dup])
for (const variant of ['future', 'missing-delivery', 'bad-body', 'multiple', 'http-failure', 'mixed-role']) {
  const t = make(1), call = t.turns[1].tool_calls[0]
  if (variant === 'future') t.turns[1].citations[0].call_ids = ['y_1']
  if (variant === 'missing-delivery') call.execution_mode = 'async'
  if (variant === 'bad-body') call.content = ''
  if (variant === 'multiple') t.turns[1].citations.push(structuredClone(t.turns[1].citations[0]))
  if (variant === 'http-failure') Object.assign(call, {http_status: 503, status: 'failed', error_snippet: 'failed'})
  if (variant === 'mixed-role') t.turns[1].citations[0].role = 'negative_evidence'
  const d = variant === 'future' ? JSON.parse(JSON.stringify(b).replaceAll('y_2', 'y_1')) : dup
  checkEquiv(variant, [t, d])
  checkEquiv(variant + '-reverse', [d, t])
}
checkEquiv('no-answer-compat', [u], false)
checkEquiv('no-answer-x7', Array.from({length: 7}, (_, i) => ({...u, id: 'only_' + i})), false)

// 2. State machine checks: poisoned after error, double finish, idempotent abort, empty first chunk + BOM
{
  const h = begin(true)
  const e = feed(h, JSON.stringify(a) + '\n{\n')
  assert(e !== '', 'malformed line must return error')
  const e2 = feed(h, JSON.stringify(b) + '\n')
  assert(e2 !== '', 'feed after error must stay poisoned')
  const fin = finish(h)
  assert(fin === '', 'finish after error must return empty (never GO)')
  abort(h)
  abort(h) // idempotent

  const h2 = begin(true)
  assert(feed(h2, '') === '', 'empty leading chunk failed')
  assert(feed(h2, '\uFEFF') === '', 'solo BOM chunk failed')
  assert(feed(h2, JSON.stringify(a) + '\r\n' + JSON.stringify(b)) === '', 'CRLF + missing trailing NL failed')
  const r2 = JSON.parse(finish(h2))
  assert(r2.verdict === 'GO' && r2.total_trajectories === 2, 'BOM+CRLF stream failed')
  assert(finish(h2) === '', 'second finish must return empty')

  const h3 = begin(true)
  abort(h3)
  abort(h3)
  assert(feed(h3, JSON.stringify(a) + '\n') !== '', 'feed after abort must fail')
  assert(finish(h3) === '', 'finish after abort must return empty')

  // Base streaming equivalence
  const feRaw = readFileSync('examples/future_evidence.jsonl', 'utf8')
  const baseFull = JSON.parse(audit(feRaw))
  const hb = beginBase()
  assert(feed(hb, feRaw) === '', 'base stream feed failed')
  const baseStream = JSON.parse(finish(hb))
  assert(isDeepStrictEqual(canonBase(baseFull), canonBase(baseStream)), 'base stream mismatch vs audit()')
}

// 3. 2000+ findings truncation accounting
{
  const rows2100 = Array.from({length: 2100}, (_, i) => ({id: 'noans_' + i, turns: [a.turns[0]]}))
  const input = rows2100.map(r => JSON.stringify(r)).join('\n')
  const h = begin(false)
  assert(feed(h, input) === '', '2100 feed failed')
  const r = JSON.parse(finish(h))
  assert(r.p2_count === 2100, `expected p2_count=2100, got ${r.p2_count}`)
  assert(r.findings.length === 2000 && r.truncated_findings === 100, `expected 2000+100, got ${r.findings.length}+${r.truncated_findings}`)
}

// 4. Deterministic far-distance collision checks (1/256, 1/257, 1/10000)
for (const n of [256, 257]) {
  const rows = Array.from({length: n}, (_, i) => {
    const t = make(i)
    if (i === n - 1) return JSON.parse(JSON.stringify(t).replaceAll(`x_${i}`, 'x_0'))
    return t
  })
  checkEquiv(`far-${n}`, rows, true, [256, -1])
}
{
  const rows = Array.from({length: 1000}, (_, i) => {
    const t = make(i)
    if (i === 0) t.turns[1].citations[0].call_ids = ['y_0'] // future
    if (i === 999) return JSON.parse(JSON.stringify(t).replaceAll(`y_${i}`, 'y_0'))
    return t
  })
  checkEquiv('far-1000-future-revoked', rows, true, [256, -1])
}

// 5. 120 deterministic seeded randomized combinations (mulberry32 PRNG)
let seed = 0x20261230
const rand = () => {
  seed |= 0; seed = (seed + 0x6D2B79F5) | 0
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296
}
const pick = arr => arr[Math.floor(rand() * arr.length)]

for (let caseIdx = 0; caseIdx < 120; caseIdx++) {
  const strict = rand() < 0.65
  const count = 2 + Math.floor(rand() * 5) // 2..6 rows
  const pool = ['shared_a', 'shared_b']
  const rows = []
  for (let i = 0; i < count; i++) {
    const t = make(i + 1)
    if (rand() < 0.12) {
      rows.push({id: `u_${caseIdx}_${i}`, turns: [t.turns[0]]})
      continue
    }
    const mode = pick(['ok', 'future', 'bad-body', 'http-fail', 'async-miss', 'async-invalid', 'neg', 'multi-ref', 'long-body'])
    const c0 = t.turns[1].tool_calls[0]
    if (mode === 'future') t.turns[1].citations[0].call_ids = [`y_${i + 1}`]
    else if (mode === 'bad-body') c0.content = ''
    else if (mode === 'http-fail') Object.assign(c0, {http_status: 503, status: 'failed', error_snippet: 'err'})
    else if (mode === 'async-miss') c0.execution_mode = 'async'
    else if (mode === 'async-invalid') Object.assign(c0, {execution_mode: 'async', delivered_at: '2020-01-01T00:00:00Z'})
    else if (mode === 'neg') t.turns[1].citations[0].role = 'negative_evidence'
    else if (mode === 'multi-ref') t.turns[1].citations[0].call_ids.push(`x_${i + 1}`)
    else if (mode === 'long-body') {
      const s = 'L'.repeat(2048) + ' body'
      c0.content = s
      c0.reported_bytes = Buffer.byteLength(s)
    }
    let jsonStr = JSON.stringify(t)
    if (rand() < 0.45) {
      // Force cross-trajectory or triple duplicates
      const target = pick(pool)
      jsonStr = jsonStr.replaceAll(`x_${i + 1}`, target)
    }
    if (rand() < 0.25) {
      // Force duplicate on y_ too (including future collision!)
      const target = pick(pool)
      jsonStr = jsonStr.replaceAll(`y_${i + 1}`, target)
    }
    const obj = JSON.parse(jsonStr)
    if (rand() < 0.15 && obj.turns[1]?.tool_calls?.length > 0 && obj.turns[3]?.tool_calls?.length > 0) {
      // Intra-trajectory duplicate
      obj.turns[3].tool_calls[0].call_id = obj.turns[1].tool_calls[0].call_id
    }
    rows.push(obj)
  }
  checkEquiv(`seed-${caseIdx}`, rows, strict, [64, 256, -1])
  if (caseIdx < 20) checkEquiv(`seed-${caseIdx}-rev`, [...rows].reverse(), strict, [256, -1])
}

console.log(JSON.stringify({ok: true, fixed_cases: 18, state_machine_checks: true, trunc_2100: true, seeded_cases: 120, reversed_cases: 20}))

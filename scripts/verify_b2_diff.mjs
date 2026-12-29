import {existsSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {isDeepStrictEqual} from 'node:util'

// Stage B permanent B2 differential, duplicate structural key, and snapshot-consistency suite:
// 1. All 18 cases from review-0a7b710/b2diff.mjs across 5 chunk sizes (1, 64, 256, 1024, full)
// 2. Duplicate structural keys (`shadow`, escaped `"call\u005fid"`, `"t\u0075rns"`, `"tool\u005fcalls"`)
//    rejected identically by full, B1, and B2 (both sealed-token & incremental streaming API)
// 3. Snapshot tamper tests: same-length replacement, Pass-2 truncation, stale/forged index,
//    bare array token, abort & poisoned error cleanup — zero usable stats returned on mismatch!
// 4. Independent invariant `verified + failed + unverifiable === total`
// 5. 2,100 truncation, triple dup, multi-ref shared ID, first/last swap, parallel calls,
//    BOM + CRLF + missing trailing NL + multi-byte UTF-8 split, 120 seeded + 20 reversed combos.

const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const mod = await import(pathToFileURL(existsSync(relBridge) ? relBridge : dbgBridge))
const {
  audit_provenance: full,
  b2_scan_dup_ids: scan,
  b2_stream_begin: beginB2Token,
  b2_begin: b2Begin,
  b2_feed_pass1: b2Feed1,
  b2_begin_pass2: b2Begin2,
  b2_feed_pass2: b2Feed2,
  b2_finish: b2Finish,
  b2_abort: b2Abort,
  stream_begin: b1Begin,
  stream_feed: feed,
  stream_finish: finish,
} = mod

const assert = (c, m) => { if (!c) { console.error('B2_DIFF FAILED:', m); process.exit(1) } }

function canon(r) {
  const {findings, truncated_findings, ...meta} = r
  return {
    ...meta,
    findings: findings.map(f => [f.rule_id, f.severity, f.trajectory_ref, f.location].join(' ')).sort(),
  }
}

function checkRefCounts(name, r) {
  const p = r.provenance
  assert(p.verified_citations + p.failed_citations + p.unverifiable_citations === p.total_citations,
    `${name}: verified+failed+unverifiable != total (${p.verified_citations}+${p.failed_citations}+${p.unverifiable_citations} != ${p.total_citations})`)
}

function checkB2Equiv(name, rows, strict = true, chunkSizes = [1, 64, 256, 1024, -1]) {
  const input = rows.map(x => JSON.stringify(x)).join('\n')
  const f = JSON.parse(full(input, strict))
  checkRefCounts(name + ':full', f)
  const cf = canon(f)
  const probes = []
  for (const rawSize of chunkSizes) {
    const size = rawSize === -1 ? Math.max(1, input.length) : rawSize
    const h = b2Begin(strict)
    for (let i = 0; i < input.length; i += size) {
      const e1 = b2Feed1(h, input.slice(i, i + size))
      assert(e1 === '', `${name} p1 chunk=${size} err: ${e1}`)
    }
    const eb = b2Begin2(h)
    assert(eb === '', `${name} begin_pass2 err: ${eb}`)
    for (let i = 0; i < input.length; i += size) {
      const e2 = b2Feed2(h, input.slice(i, i + size))
      assert(e2 === '', `${name} p2 chunk=${size} err: ${e2}`)
    }
    const out = b2Finish(h)
    assert(out !== '', `${name} chunk=${size} empty b2Finish`)
    const rep = JSON.parse(out)
    checkRefCounts(name + ':b2:' + size, rep)
    probes.push(rep)
  }
  const s = probes[0]
  assert(probes.every(x => isDeepStrictEqual(x, s)), `${name} B2 unstable across chunk sizes`)
  assert(isDeepStrictEqual(cf, canon(s)), `${name} full vs B2 mismatch\nfull=${JSON.stringify(cf)}\nb2=${JSON.stringify(canon(s))}`)
}

const fixture = JSON.parse(readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))
function make(i) {
  const t = JSON.parse(JSON.stringify(fixture).replaceAll('call_1', 'x_' + i).replaceAll('call_2', 'y_' + i))
  t.id = 'row_' + i
  return t
}
function collision(t) { return JSON.parse(JSON.stringify(t).replaceAll('x_2', 'x_1')) }

// 1. All 18 cases from b2diff.mjs across 5 chunk sizes
const a = make(1), b = make(2), dup = collision(b), u = {id: 'only', turns: [a.turns[0]]}
checkB2Equiv('clean', [a, b])
checkB2Equiv('no-answer', [u])
checkB2Equiv('mixed', [u, b])
checkB2Equiv('duplicate', [a, dup])
for (const variant of ['future', 'missing-delivery', 'bad-body', 'multiple', 'http-failure', 'mixed-role']) {
  const t = make(1), call = t.turns[1].tool_calls[0]
  if (variant === 'future') t.turns[1].citations[0].call_ids = ['y_1']
  if (variant === 'missing-delivery') call.execution_mode = 'async'
  if (variant === 'bad-body') call.content = ''
  if (variant === 'multiple') t.turns[1].citations.push(structuredClone(t.turns[1].citations[0]))
  if (variant === 'http-failure') Object.assign(call, {http_status: 503, status: 'failed', error_snippet: 'failed'})
  if (variant === 'mixed-role') t.turns[1].citations[0].role = 'negative_evidence'
  const d = variant === 'future' ? JSON.parse(JSON.stringify(b).replaceAll('y_2', 'y_1')) : dup
  checkB2Equiv(variant, [t, d])
  checkB2Equiv(variant + '-reverse', [d, t])
}
checkB2Equiv('no-answer-compat', [u], false)
checkB2Equiv('no-answer-x7', Array.from({length: 7}, (_, i) => ({...u, id: 'only_' + i})), false)

// 2. Duplicate structural keys (`shadow` & escaped equivalent keys) rejected across full, B1, and B2
const one = JSON.stringify(a), two = JSON.stringify(b)
const dupKeyInputs = [
  ['shadow', one + '\n' + two.replace('"call_id":"x_2"', '"call_id":"x_1","call_id":"x_2"')],
  ['esc-call-id', one + '\n' + two.replace('"call_id":"x_2"', '"call_id":"x_1","call\\u005fid":"x_2"')],
  ['esc-turns', one.replace('"turns":', '"t\\u0075rns":[],"turns":')],
  ['esc-tool-calls', one.replace('"tool_calls":', '"tool\\u005fcalls":[],"tool_calls":')],
]
for (const [k, raw] of dupKeyInputs) {
  assert(full(raw, true) === '', `${k}: full must reject duplicate structural key`)
  const hb1 = b1Begin(true)
  assert(feed(hb1, raw + '\n') !== '' && finish(hb1) === '', `${k}: B1 must reject duplicate structural key`)
  assert(scan(raw) === '', `${k}: B2 scan must reject duplicate structural key`)
  const hb2 = b2Begin(true)
  assert(b2Feed1(hb2, raw + '\n') !== '' && b2Begin2(hb2) !== '' && b2Finish(hb2) === '', `${k}: B2 streaming must reject & poison`)
}

// 3. Valid escaped `call_id` value (not key) & unrelated nested `"call_id"`
{
  const escVal = one + '\n' + JSON.stringify(dup).replace('"call_id":"x_1"', '"call_id":"x_\\u0031"')
  const tok = scan(escVal)
  assert(tok !== '' && JSON.parse(tok).dups.includes('x_1'), 'escaped value dup must be detected')
  const h = beginB2Token(tok, true)
  assert(h > 0 && feed(h, escVal) === '', 'valid token feed failed')
  const rep = JSON.parse(finish(h))
  assert(isDeepStrictEqual(canon(JSON.parse(full(escVal, true))), canon(rep)), 'escaped value full vs B2 mismatch')

  const extra = one + '\n' + two.replace('"id":', '"extra":{"call_id":"x_1"},"id":')
  const tokE = scan(extra)
  assert(JSON.parse(tokE).dups.length === 0, 'unrelated nested decoy must not trigger dup')
}

// 4. Snapshot tamper tests: stale index, same-length replacement, truncation, bare array token, abort
{
  const plain = one + '\n' + two
  const dupInput = one + '\n' + JSON.stringify(dup)
  const staleTok = scan(plain)
  const hs = beginB2Token(staleTok, true)
  assert(feed(hs, dupInput) === '', 'feed succeeded before finish check')
  assert(finish(hs) === '', 'stale snapshot MUST return empty string (zero usable stats!)')

  // Same-length replacement preserving byte/char length
  const sameLen = dupInput.replace('row_2', 'row_9')
  assert(sameLen.length === dupInput.length, 'same-length test precondition')
  const hSame = b2Begin(true)
  assert(b2Feed1(hSame, dupInput) === '' && b2Begin2(hSame) === '' && b2Feed2(hSame, sameLen) === '', 'same-len feed')
  assert(b2Finish(hSame) === '', 'same-length replacement MUST fail snapshot check')

  // Pass-2 truncation
  const hTrunc = b2Begin(true)
  assert(b2Feed1(hTrunc, dupInput) === '' && b2Begin2(hTrunc) === '' && b2Feed2(hTrunc, one) === '', 'trunc feed')
  assert(b2Finish(hTrunc) === '', 'Pass-2 truncation MUST fail snapshot check')

  // Bare array token / forged token rejected
  assert(beginB2Token('["x_1"]', true) === -1, 'bare array token must be rejected')
  assert(beginB2Token('{"dups":[],"len":0,"h1":"bad","h2":"bad"}', true) === -1, 'forged hex token must be rejected')

  // Idempotent abort & error cleanup
  const ha = b2Begin(true)
  b2Abort(ha)
  b2Abort(ha)
  assert(b2Feed1(ha, one) !== '' && b2Finish(ha) === '', 'aborted B2 session must stay closed')
}

// 5. BOM + CRLF + multi-byte UTF-8 + missing trailing NL + 2100 truncation + triple dup + first/last swap
{
  const multi = '\uFEFF' + JSON.stringify({...a, turns: [{...a.turns[0], content: '中文🚀'}, ...a.turns.slice(1)]}) + '\r\n' + JSON.stringify(b)
  const h = b2Begin(true)
  assert(b2Feed1(h, '') === '' && b2Feed1(h, multi.slice(0, 1)) === '' && b2Feed1(h, multi.slice(1)) === '', 'B2 p1 bom/crlf')
  assert(b2Begin2(h) === '', 'B2 begin2 bom/crlf')
  for (let i = 0; i < multi.length; i += 17) assert(b2Feed2(h, multi.slice(i, i + 17)) === '', 'B2 p2 char split')
  const r = JSON.parse(b2Finish(h))
  assert(isDeepStrictEqual(canon(JSON.parse(full(multi, true))), canon(r)), 'B2 bom/crlf/utf8 mismatch')

  const rows2100 = Array.from({length: 2100}, (_, i) => ({id: 'noans_' + i, turns: [a.turns[0]]}))
  const inp2100 = rows2100.map(x => JSON.stringify(x)).join('\n')
  const h2 = b2Begin(false)
  assert(b2Feed1(h2, inp2100) === '' && b2Begin2(h2) === '' && b2Feed2(h2, inp2100) === '', 'B2 2100 feed')
  const r2 = JSON.parse(b2Finish(h2))
  assert(r2.p2_count === 2100 && r2.findings.length === 2000 && r2.truncated_findings === 100, 'B2 2100 truncation mismatch')

  // Triple dup + first/last swap
  const c = collision(make(3)).replaceAll ? null : JSON.parse(JSON.stringify(make(3)).replaceAll('x_3', 'x_1'))
  checkB2Equiv('triple-dup', [a, dup, c], true, [256, -1])
  checkB2Equiv('triple-dup-swap', [c, dup, a], true, [256, -1])
}

// 6. 120 deterministic seeded combinations + 20 reversed
let seed = 0x20261231
const rand = () => {
  seed |= 0; seed = (seed + 0x6D2B79F5) | 0
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296
}
const pick = arr => arr[Math.floor(rand() * arr.length)]
for (let ci = 0; ci < 120; ci++) {
  const strict = rand() < 0.65
  const count = 2 + Math.floor(rand() * 5)
  const pool = ['sh_a', 'sh_b']
  const rows = []
  for (let i = 0; i < count; i++) {
    const t = make(i + 1)
    if (rand() < 0.12) { rows.push({id: `u_${ci}_${i}`, turns: [t.turns[0]]}); continue }
    const mode = pick(['ok', 'future', 'bad-body', 'http-fail', 'async-miss', 'async-invalid', 'neg', 'multi-ref', 'long'])
    const c0 = t.turns[1].tool_calls[0]
    if (mode === 'future') t.turns[1].citations[0].call_ids = [`y_${i + 1}`]
    else if (mode === 'bad-body') c0.content = ''
    else if (mode === 'http-fail') Object.assign(c0, {http_status: 503, status: 'failed', error_snippet: 'err'})
    else if (mode === 'async-miss') c0.execution_mode = 'async'
    else if (mode === 'async-invalid') Object.assign(c0, {execution_mode: 'async', delivered_at: '2020-01-01T00:00:00Z'})
    else if (mode === 'neg') t.turns[1].citations[0].role = 'negative_evidence'
    else if (mode === 'multi-ref') t.turns[1].citations[0].call_ids.push(`x_${i + 1}`)
    else if (mode === 'long') { const s = 'L'.repeat(1024); c0.content = s; c0.reported_bytes = s.length }
    let j = JSON.stringify(t)
    if (rand() < 0.45) j = j.replaceAll(`x_${i + 1}`, pick(pool))
    if (rand() < 0.25) j = j.replaceAll(`y_${i + 1}`, pick(pool))
    const obj = JSON.parse(j)
    if (rand() < 0.15 && obj.turns[1]?.tool_calls?.length > 0 && obj.turns[3]?.tool_calls?.length > 0) {
      obj.turns[3].tool_calls[0].call_id = obj.turns[1].tool_calls[0].call_id
    }
    rows.push(obj)
  }
  checkB2Equiv(`b2-seed-${ci}`, rows, strict, [256, -1])
  if (ci < 20) checkB2Equiv(`b2-seed-${ci}-rev`, [...rows].reverse(), strict, [256, -1])
}

console.log(JSON.stringify({ok: true, fixed_cases: 18, dup_key_checks: 4, tamper_checks: 6, trunc_2100: true, seeded_cases: 120, reversed_cases: 20}))

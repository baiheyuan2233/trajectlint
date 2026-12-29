import {spawnSync} from 'node:child_process'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Stage A permanent CLI & unified-CLI contract regression suite:
// - schema.mjs parity (extra fields & PII in identifiers exit 2 across normal & --stream)
// - cli-check.mjs parity (batch7==stream7, normal==stream-default, malformed exit 2)
// - --stream flag conflict rejection (--redact / --otlp exit 2, never silent fallback)
// - empty chunk, split 3-byte UTF-8 BOM, CRLF, missing trailing newline, >16 MiB line rejection
// - audit_unified.mjs --sidecar dual-dimension checks (email, secret, clean, bad-binding,
//   uncovered field, outside-repo CWD, directory with spaces, invalid combo, stdin, zero echo)

const assert = (c, m) => { if (!c) { console.error('CLI_CONTRACTS FAILED:', m); process.exit(1) } }
const repoRoot = resolve('.')
const cliPath = resolve('cli.mjs')
const unifiedPath = resolve('scripts/audit_unified.mjs')
const fixed = JSON.parse(readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))
const futureRaw = readFileSync('examples/future_evidence.jsonl', 'utf8')
const SENTINEL_EMAIL = 'sample@audit.invalid'
const SENTINEL_SECRET = 'sk-proj-syntheticTESTVALUE1234567890'

function runNode(script, args, opts = {}) {
  const res = spawnSync(process.execPath, [script, ...args], {
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
    cwd: opts.cwd ?? repoRoot,
    input: opts.input,
  })
  if (res.error) throw res.error
  let json = null
  try { json = JSON.parse((res.stdout || res.stderr).trim()) } catch {}
  return {status: res.status, stdout: res.stdout, stderr: res.stderr, json, combined: (res.stdout || '') + (res.stderr || '')}
}

const tmpBase = mkdtempSync(join(tmpdir(), 'tl contracts dir-'))
try {
  // 1. Schema & identifier PII parity (mirrors review-c282820/schema.mjs + extended matrix)
  const badMutations = [
    ['extra-root-field', t => { t.extra_field = SENTINEL_EMAIL }],
    ['pii-in-id', t => { t.id = SENTINEL_EMAIL }],
    ['pii-in-call-id', t => { t.turns[1].tool_calls[0].call_id = SENTINEL_EMAIL }],
    ['pii-in-claim-id', t => { t.turns[1].citations[0].claim_id = SENTINEL_EMAIL }],
    ['pii-in-retry-of', t => { t.turns[1].tool_calls[0].retry_of = SENTINEL_EMAIL }],
    ['pii-in-parallel-group', t => { t.turns[1].tool_calls[0].parallel_group = SENTINEL_EMAIL }],
    ['pii-in-tool-name', t => { t.turns[1].tool_calls[0].tool_name = SENTINEL_EMAIL }],
    ['pii-in-ref-call-ids', t => { t.referenced_call_ids = [SENTINEL_EMAIL] }],
    ['pii-in-cited-call-ids', t => { t.turns[1].cited_call_ids = [SENTINEL_EMAIL] }],
    ['unknown-turn-field', t => { t.turns[0].unknown_col = 'x' }],
    ['unknown-call-field', t => { t.turns[1].tool_calls[0].unknown_col = 'x' }],
    ['unknown-cit-field', t => { t.turns[1].citations[0].unknown_col = 'x' }],
    ['bad-http-status-type', t => { t.turns[1].tool_calls[0].http_status = '200' }],
    ['bad-turn-index-neg', t => { t.turns[0].turn_index = -1 }],
    ['both-content-and-extracted', t => { t.turns[1].tool_calls[0].extracted_full_text = 'dup' }],
  ]
  for (const [name, mutate] of badMutations) {
    const t = structuredClone(fixed)
    mutate(t)
    const raw = JSON.stringify(t)
    for (const stream of [false, true]) {
      const r = runNode(cliPath, [...(stream ? ['--stream'] : []), '--provenance-strict', '-'], {input: raw})
      assert(r.status === 2, `${name} stream=${stream} expected exit 2, got ${r.status}`)
      assert(!r.combined.includes(SENTINEL_EMAIL), `${name} stream=${stream} echoed sentinel`)
    }
  }

  // 2. Default semantics parity: normal vs --stream, batch7 vs stream7
  const n0 = runNode(cliPath, ['-'], {input: futureRaw})
  const s0 = runNode(cliPath, ['--stream', '-'], {input: futureRaw})
  assert(n0.status === 0 && s0.status === 0 && n0.json.verdict === 'GO' && s0.json.verdict === 'GO' && n0.json.score === s0.json.score,
    `default mode mismatch: normal=${n0.status}/${n0.json?.verdict}/${n0.json?.score}, stream=${s0.status}/${s0.json?.verdict}/${s0.json?.score}`)

  const rows7 = Array.from({length: 7}, (_, i) => JSON.stringify({id: 'item' + i, turns: [fixed.turns[0]]})).join('\n')
  const b7 = runNode(cliPath, ['--provenance', '-'], {input: rows7})
  const st7 = runNode(cliPath, ['--stream', '--provenance', '-'], {input: rows7})
  assert(b7.status === 0 && st7.status === 0 && b7.json.verdict === 'GO' && st7.json.score === 86 && st7.json.score === 86 && st7.json.findings.length === 7,
    `batch7 vs stream7 mismatch: ${b7.json?.score}/${b7.json?.findings?.length} vs ${st7.json?.score}/${st7.json?.findings?.length}`)

  // 3. Incompatible --stream flag combos must exit 2 (never silent fallback)
  const outRed = join(tmpBase, 'never.jsonl')
  assert(runNode(cliPath, ['--stream', '-', '--redact', outRed], {input: JSON.stringify(fixed)}).status === 2, '--stream --redact must exit 2')
  assert(runNode(cliPath, ['--stream', '--otlp', '-'], {input: '{}'}).status === 2, '--stream --otlp must exit 2')

  // 4. Streaming framing: CRLF + BOM + missing trailing newline + malformed line + >16 MiB line
  const bomBuf = Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(JSON.stringify(fixed) + '\r\n' + JSON.stringify({...fixed, id: 'r2', referenced_call_ids: ['c3', 'c4'], turns: fixed.turns.map((t, ti) => ({...t, tool_calls: t.tool_calls?.map((c, ci) => ({...c, call_id: ti === 1 ? 'c3' : 'c4'})) ?? undefined, citations: t.citations?.map(ct => ({...ct, call_ids: ct.call_ids.map(id => id === 'call_1' ? 'c3' : 'c4')})) ?? undefined}))}))])
  const bomFile = join(tmpBase, 'bom crlf.jsonl')
  writeFileSync(bomFile, bomBuf)
  const bomRes = runNode(cliPath, ['--stream', '--provenance-strict', bomFile])
  assert(bomRes.status === 0 && bomRes.json.verdict === 'GO' && bomRes.json.total_trajectories === 2, `BOM CRLF stream failed: ${bomRes.status} ${bomRes.combined}`)

  const malRes = runNode(cliPath, ['--stream', '--provenance-strict', '-'], {input: JSON.stringify(fixed) + '\n{\n' + JSON.stringify(fixed)})
  assert(malRes.status === 2, 'malformed line must exit 2 and not recover')

  // >16 MiB complete line followed by valid line -> must exit 2 and never recover
  const hugeLine = JSON.stringify({...fixed, turns: [{...fixed.turns[0], content: 'A'.repeat(16 * 1024 * 1024 + 64)}]})
  const hugeFile = join(tmpBase, 'huge.jsonl')
  writeFileSync(hugeFile, hugeLine + '\n' + JSON.stringify(fixed) + '\n')
  const hugeRes = runNode(cliPath, ['--stream', '--provenance-strict', hugeFile])
  assert(hugeRes.status === 2, `>16 MiB line must exit 2, got ${hugeRes.status}`)

  // 5. audit_unified.mjs --sidecar dual-dimension + external CWD + spaces + error combos
  const baseTrace = JSON.parse(readFileSync('integration/moon_trace/fixtures/batch.jsonl', 'utf8').split(/\r?\n/)[0])
  baseTrace.end_time_ms = baseTrace.spans.span_1.end_time_ms
  baseTrace.spans.span_1.input = 'clean input'
  baseTrace.spans.span_1.output = 'clean root output text sufficiently long for auditing'
  baseTrace.spans.span_2.input = 'clean span input'
  baseTrace.spans.span_2.output = 'A complete clean tool output for dual-dimension sidecar verification.'
  const sp2 = baseTrace.spans.span_2
  const mkSidecar = (tr, override = {}) => ({
    trace_id: tr.id,
    turns: [{role: 'assistant', turn_index: 1, timestamp: new Date(sp2.end_time_ms + 2000).toISOString(), citations: [{claim_id: 'claim', span_ids: [sp2.id], role: 'supporting'}]}],
    span_bindings: [{span_id: sp2.id, expected_tool_name: sp2.name, expected_end_time_ms: sp2.end_time_ms, delivered_at: new Date(sp2.end_time_ms + 1000).toISOString()}],
    ...override,
  })
  const scPath = join(tmpBase, 'side car.json')
  const trClean = join(tmpBase, 'clean trace.json')
  writeFileSync(trClean, JSON.stringify(baseTrace))
  writeFileSync(scPath, JSON.stringify(mkSidecar(baseTrace)))

  // Clean trace + valid sidecar from external CWD with spaces
  const uClean = runNode(unifiedPath, ['--format', 'moon_trace', '--sidecar', scPath, trClean], {cwd: tmpBase})
  assert(uClean.status === 0 && uClean.json.verdict === 'GO' && uClean.json.publishable === true && uClean.json.source_publishable === true && uClean.json.pairing_verdict === 'GO',
    `clean paired failed: exit=${uClean.status} body=${uClean.combined}`)

  // Email in source trace + valid sidecar -> MUST exit 1 HOLD (never masked by pairing GO!)
  const tEmail = structuredClone(baseTrace)
  tEmail.spans.span_2.input = SENTINEL_EMAIL
  const uEmail = runNode(unifiedPath, ['--format', 'moon_trace', '--sidecar', scPath, '-'], {input: JSON.stringify(tEmail)})
  assert(uEmail.status === 1 && uEmail.json.verdict === 'HOLD' && uEmail.json.publishable === false && uEmail.json.source_publishable === false && uEmail.json.pairing_only_verdict === 'GO' && !uEmail.combined.includes(SENTINEL_EMAIL),
    `email+pair must HOLD exit 1 without echo: ${uEmail.status} ${uEmail.combined}`)

  // Secret in source trace + valid sidecar -> HOLD exit 1
  const tSec = structuredClone(baseTrace)
  tSec.spans.span_2.output = `api_key=${SENTINEL_SECRET}`
  const uSec = runNode(unifiedPath, ['--format', 'moon_trace', '--sidecar', scPath, '-'], {input: JSON.stringify(tSec)})
  assert(uSec.status === 1 && uSec.json.verdict === 'HOLD' && !uSec.combined.includes(SENTINEL_SECRET),
    `secret+pair must HOLD exit 1 without echo`)

  // Unknown extension field in source trace + valid sidecar -> HOLD exit 1
  const tExt = structuredClone(baseTrace)
  tExt.extra_unreviewed = 'unreviewed'
  const uExt = runNode(unifiedPath, ['--format', 'moon_trace', '--sidecar', scPath, '-'], {input: JSON.stringify(tExt)})
  assert(uExt.status === 1 && uExt.json.verdict === 'HOLD' && uExt.json.source_publishable === false,
    `ext+pair must HOLD exit 1`)

  // Clean trace + wrong binding -> HOLD exit 1
  const badSc = join(tmpBase, 'bad_side.json')
  writeFileSync(badSc, JSON.stringify(mkSidecar(baseTrace, {span_bindings: [{span_id: sp2.id, expected_tool_name: 'wrong.tool', expected_end_time_ms: sp2.end_time_ms}]})))
  const uBadBind = runNode(unifiedPath, ['--format', 'moon_trace', '--sidecar', badSc, trClean], {cwd: tmpBase})
  assert(uBadBind.status === 1 && uBadBind.json.verdict === 'HOLD' && uBadBind.json.pairing_verdict === 'HOLD',
    `bad binding must HOLD exit 1`)

  // Invalid combos & malformed sidecar -> exit 2
  assert(runNode(unifiedPath, ['--format', 'trajectlint', '--sidecar', scPath, 'examples/future_evidence_fixed.jsonl']).status === 2, 'trajectlint+--sidecar must exit 2')
  const brokenSc = join(tmpBase, 'broken.json')
  writeFileSync(brokenSc, '{bad json')
  assert(runNode(unifiedPath, ['--format', 'moon_trace', '--sidecar', brokenSc, trClean]).status === 2, 'broken sidecar must exit 2')
  assert(runNode(unifiedPath, ['--format']).status === 2, 'missing --format value must exit 2')

  // Outside-repo CWD on trajectlint format via audit_unified.mjs
  const uOutside = runNode(unifiedPath, [resolve('examples/future_evidence_fixed.jsonl')], {cwd: tmpBase})
  assert(uOutside.status === 0 && uOutside.json.verdict === 'GO', `outside-repo trajectlint failed: ${uOutside.status} ${uOutside.combined}`)

  console.log(JSON.stringify({ok: true, schema_mutations: badMutations.length, stream_framing: true, unified_sidecar_checks: 8}))
} finally {
  rmSync(tmpBase, {recursive: true, force: true})
}

import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Stage A comprehensive table-driven + fixed-seed fuzz regression suite:
// - Verifies BOTH source `scripts/audit_unified.mjs` AND unpacked `trajectlint-cli-<ver>.zip`
// - Covers ALL 11 `paired.mjs` cases + forward/reversed duplicate orders + raw & Unicode-escaped keys
//   + nested objects + legal cross-object same keys + CRLF/BOM/array/string-JSON/depth>128/empty-line/cross-line
// - Runs a fixed-seed (20261230) 200-object randomized duplicate/sidecar-extension/email/clean matrix
//   asserting zero false GO/publishable=true and zero raw sentinel echo.

const assert = (c, m) => { if (!c) { console.error('PAIRED_ADAPTERS_FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const cliZip = resolve(`_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(cliZip), `CLI bundle missing: ${cliZip}`)

const MAIL = 'synthetic_marker@trace.invalid'
const ts = n => new Date(Date.UTC(2026, 11, 30, 10, 0, n)).toISOString()
const ms = n => Date.parse(ts(n))
const span = (id, parent_id, name, start, end) => ({
  id, trace_id: 'T', parent_id, name,
  start_time_ms: ms(start), end_time_ms: ms(end), duration_ms: 1000 * (end - start),
  input: 'clean',
  output: 'A complete, unambiguous tool result used for testing the binding of a single answer.',
  status: 'Ok', metadata: {}, error_message: null, events: [],
})
const baseTrace = {id: 'T', start_time_ms: ms(0), end_time_ms: ms(6), root_span_id: 'r', spans: {r: span('r', null, 'agent.run', 0, 6), s: span('s', 'r', 'tool.fetch', 1, 3)}}
const baseSc = {trace_id: 'T', turns: [{role: 'assistant', turn_index: 1, timestamp: ts(5), citations: [{claim_id: 'q', span_ids: ['s'], role: 'supporting'}]}], span_bindings: [{span_id: 's', expected_tool_name: 'tool.fetch', expected_end_time_ms: ms(3), delivered_at: ts(4)}]}

const tStr = JSON.stringify(baseTrace)
const sStr = JSON.stringify(baseSc)
const kDel = '"delivered_at":'

function makeDeepJson(depth) {
  return '{"a":'.repeat(depth) + '1' + '}'.repeat(depth)
}

const tmp = mkdtempSync(join(tmpdir(), 'tl-paired-reg-'))
try {
  const distDir = join(tmp, 'dist')
  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', cliZip, distDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', cliZip, distDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)

  const targets = [
    ['source', resolve('scripts/audit_unified.mjs')],
    ['bundle', join(distDir, 'audit_unified.mjs')],
  ]
  const scPath = join(tmp, 'sidecar.json')

  function runPaired(entry, input, side) {
    writeFileSync(scPath, side, 'utf8')
    const r = spawnSync(process.execPath, [entry, '--format', 'moon_trace', '--sidecar', scPath, '-'], {input, encoding: 'utf8'})
    let j = null
    try { j = JSON.parse(r.stdout || '{}') } catch {}
    const echo = (r.stdout + r.stderr).includes(MAIL)
    assert(!echo, `sentinel echoed on ${entry}`)
    return {exit: r.status, verdict: j?.verdict ?? null, publishable: j?.publishable ?? null, json: j}
  }

  function runFormat(entry, fmt, input) {
    const r = spawnSync(process.execPath, [entry, '--format', fmt, '-'], {input, encoding: 'utf8'})
    let j = null
    try { j = JSON.parse(r.stdout || '{}') } catch {}
    const echo = (r.stdout + r.stderr).includes(MAIL)
    assert(!echo, `sentinel echoed on ${entry}/${fmt}`)
    return {exit: r.status, verdict: j?.verdict ?? j?.privacy_verdict ?? null, publishable: j?.publishable ?? null, json: j}
  }

  // 1. Table-driven paired regression (forward/reversed duplicate, escaped, nested, legal cross-object, BOM/CRLF, string-JSON, depth>128)
  const pairedTable = [
    ['clean', tStr, sStr, 0, true],
    ['clean_bom_crlf', '\uFEFF' + tStr + '\r\n\r\n', '\uFEFF' + sStr + '\r\n', 0, true],
    ['clean_string_fake_json', tStr.replace('"input":"clean"', '"input":"{\\"a\\":1,\\"a\\":2}"'), sStr, 0, true],
    ['earlyAnswer', tStr, sStr.replace(ts(5), ts(2)), 1, false],
    ['lateDelivery', tStr, sStr.replace(ts(4), ts(6)), 1, false],
    ['twoDeliveriesOneKey_fwd', tStr, sStr.replace(kDel, kDel + JSON.stringify(ts(6)) + ',' + kDel), 2, null],
    ['twoDeliveriesOneKey_rev', tStr, sStr.replace(kDel + JSON.stringify(ts(4)), kDel + JSON.stringify(ts(4)) + ',' + kDel + JSON.stringify(ts(6))), 2, null],
    ['twoDeliveriesEscaped', tStr, sStr.replace(kDel, kDel + JSON.stringify(ts(6)) + ',"delivered\\u005fat":'), 2, null],
    ['twoAnswersOneKey_fwd', tStr, sStr.replace('"timestamp":', '"timestamp":' + JSON.stringify(ts(2)) + ',"timestamp":'), 2, null],
    ['twoAnswersOneKey_rev', tStr, sStr.replace('"timestamp":' + JSON.stringify(ts(5)), '"timestamp":' + JSON.stringify(ts(5)) + ',"timestamp":' + JSON.stringify(ts(2))), 2, null],
    ['sidecarClaimEmail', tStr, sStr.replace('"q"', JSON.stringify(MAIL)), 1, false],
    ['sidecarToolNameEmail', tStr, sStr.replace('"tool.fetch"', JSON.stringify(MAIL)), 1, false],
    ['sidecarExtension', tStr, JSON.stringify({...baseSc, note: MAIL}), 2, null],
    ['sidecarNestedExtension', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], extra: MAIL}]}), 2, null],
    ['sidecarCitExtension', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], citations: [{...baseSc.turns[0].citations[0], extra: MAIL}]}]}), 2, null],
    ['sidecarBindingExtension', tStr, JSON.stringify({...baseSc, span_bindings: [{...baseSc.span_bindings[0], extra: MAIL}]}), 2, null],
    ['traceEmail', tStr.replace('"input":"clean"', '"input":"' + MAIL + '"'), sStr, 1, false],
    ['traceDuplicatedInput_fwd', tStr.replace('"input":"clean"', '"input":"' + MAIL + '","input":"clean"'), sStr, 2, null],
    ['traceDuplicatedInput_rev', tStr.replace('"input":"clean"', '"input":"clean","input":"' + MAIL + '"'), sStr, 2, null],
    ['traceStatusConflict', tStr.replaceAll('"status":"Ok"', '"status":"Running","status":"Ok"'), sStr, 2, null],
    ['traceNestedDupMetadata', tStr.replace('"metadata":{}', '"metadata":{"k":"' + MAIL + '","k":"clean"}'), sStr, 2, null],
    ['traceEscapedDupInput', tStr.replace('"input":"clean"', '"in\\u0070ut":"' + MAIL + '","input":"clean"'), sStr, 2, null],
    ['sidecarTooDeep', tStr, makeDeepJson(140), 2, null],
    ['traceTooDeep', makeDeepJson(140), sStr, 2, null],
    // Stage A (review-1987b75/fields.mjs): complete sidecar schema, type, role & privacy matrix
    ['indexText', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], turn_index: 'oops'}]}), 2, null],
    ['indexEmail', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], turn_index: MAIL}]}), 2, null],
    ['badIndex', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], turn_index: -1}]}), 2, null],
    ['zeroIndex', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], turn_index: 0}]}), 2, null],
    ['indexDecimal', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], turn_index: 1.25}]}), 2, null],
    ['indexPreciseFloat', tStr, sStr.replace('"turn_index":1', '"turn_index":1.00000000000000001'), 2, null],
    ['userCitation', tStr, JSON.stringify({...baseSc, turns: [...baseSc.turns, {role: 'user', turn_index: 2, timestamp: ts(6), citations: [{claim_id: MAIL, span_ids: ['s']}]}]}), 2, null],
    ['userEmptyCitations', tStr, JSON.stringify({...baseSc, turns: [...baseSc.turns, {role: 'user', turn_index: 2, timestamp: ts(6), citations: []}]}), 0, true],
    ['userTime', tStr, JSON.stringify({...baseSc, turns: [...baseSc.turns, {role: 'user', turn_index: 2, timestamp: 'bad'}]}), 2, null],
    ['citationId_unlinked', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], citations: [{...baseSc.turns[0].citations[0], call_ids: [MAIL]}]}]}), 2, null],
    ['callType_unlinked', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], citations: [{...baseSc.turns[0].citations[0], call_ids: MAIL}]}]}), 2, null],
    ['callNested_unlinked', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], citations: [{...baseSc.turns[0].citations[0], call_ids: [{id: MAIL}]}]}]}), 2, null],
    ['citedType_unlinked', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], cited_call_ids: MAIL}]}), 2, null],
    ['citedNested_unlinked', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], cited_call_ids: [[MAIL]]}]}), 2, null],
    ['userIds_unlinked', tStr, JSON.stringify({...baseSc, turns: [...baseSc.turns, {role: 'user', turn_index: 2, timestamp: ts(6), cited_call_ids: [MAIL]}]}), 2, null],
    ['wrongTarget_unlinked', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], citations: [{...baseSc.turns[0].citations[0], call_ids: ['missing']}]}]}), 2, null],
    ['spanIdsBadElem', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], citations: [{...baseSc.turns[0].citations[0], span_ids: [{id: MAIL}]}]}]}), 2, null],
    ['contentEmail', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], content: MAIL}]}), 1, false],
    ['userContentEmail', tStr, JSON.stringify({...baseSc, turns: [...baseSc.turns, {role: 'user', turn_index: 2, timestamp: ts(6), content: MAIL}]}), 1, false],
    ['contentKV_wrongType', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], content: {api_key: 'synthetic_value_123'}}]}), 2, null],
    ['rawTiming', tStr, JSON.stringify({...baseSc, turns: [{...baseSc.turns[0], timestamp: ts(2)}]}), 1, false],
    ['missingTime', tStr, JSON.stringify({...baseSc, turns: [{role: 'assistant', turn_index: 1, citations: baseSc.turns[0].citations}]}), 1, false],
  ]

  let tableChecks = 0
  for (const [label, entry] of targets) {
    for (const [name, input, side, expExit, expPub] of pairedTable) {
      const res = runPaired(entry, input, side)
      assert(res.exit === expExit, `${label}/${name}: expected exit ${expExit}, got ${res.exit} (${JSON.stringify(res.json)})`)
      if (expPub !== null) {
        assert(res.publishable === expPub, `${label}/${name}: expected publishable=${expPub}, got ${res.publishable}`)
      }
      if (name === 'sidecarClaimEmail') {
        assert(res.json?.source_publishable === true && res.json?.sidecar_privacy_verdict === 'HOLD' && res.json?.sidecar_publishable === false,
          `${label}/sidecarClaimEmail: expected separated verdicts, got ${JSON.stringify(res.json)}`)
      }
      tableChecks++
    }
    // Cross-line same keys legal in Moon Trace, duplicate key in OpenHands rejected with exit 2
    const ohClean = JSON.stringify({trajectory: [{content: 'clean'}]})
    const ohDup = '{"trajectory":[{"content":"' + MAIL + '","content":"clean"}]}'
    const ohDupEsc = '{"trajectory":[{"con\\u0074ent":"' + MAIL + '","content":"clean"}]}'
    assert(runFormat(entry, 'openhands', '\uFEFF' + ohClean + '\r\n' + ohClean).exit === 0, `${label}/oh_cross_line_clean`)
    assert(runFormat(entry, 'openhands', ohDup).exit === 2, `${label}/oh_dup_must_exit_2`)
    assert(runFormat(entry, 'openhands', ohDupEsc).exit === 2, `${label}/oh_dup_esc_must_exit_2`)
    assert(runFormat(entry, 'openhands', '[' + ohDup + ']').exit === 2, `${label}/oh_arr_dup_must_exit_2`)
    assert(runFormat(entry, 'moon_trace', tStr.replace('"input":"clean"', '"input":"' + MAIL + '","input":"clean"')).exit === 2, `${label}/mt_dup_input_exit_2`)
    assert(runFormat(entry, 'trajectlint', '\uFEFF' + JSON.stringify(JSON.parse(readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))) + '\r\n').exit === 0, `${label}/tl_bom_crlf_clean`)
    tableChecks += 6
  }

  // 2. Fixed-seed (20261230) 200-object randomized duplicate/extension/email/clean matrix (source bridge direct + unified spot-check)
  // Run deterministic fuzz against source unified CLI directly (200 cases would be ~12s? Batch with fast check on 200 objects via bridge!)
  const {pathToFileURL} = await import('node:url')
  const mtBridge = await import(pathToFileURL(resolve('integration/_build/js/release/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js')))
  const ohBridge = await import(pathToFileURL(resolve('integration/_build/js/release/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js')))
  let seed = 20261230
  const rand = n => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) % n)
  let fuzzCount = 0
  const minFailures = []
  for (let i = 0; i < 200; i++) {
    const kind = rand(6)
    let tIn = tStr
    let sIn = sStr
    let exp = 'GO'
    if (kind === 1) { sIn = sStr.replace(kDel, kDel + JSON.stringify(ts(6)) + ',' + kDel); exp = 'ERR' }
    else if (kind === 2) { sIn = sStr.replace('"delivered_at"', '"delivered\\u005fat":' + JSON.stringify(ts(6)) + ',"delivered_at"'); exp = 'ERR' }
    else if (kind === 3) { sIn = sStr.replace('"q"', JSON.stringify(MAIL)); exp = 'HOLD' }
    else if (kind === 4) { sIn = JSON.stringify({...baseSc, ['ext_' + i]: MAIL}); exp = 'ERR' }
    else if (kind === 5) { tIn = tStr.replace('"input":"clean"', '"input":"' + MAIL + '","input":"clean"'); exp = 'ERR' }
    const raw = mtBridge.audit_moon_trace_paired(tIn, sIn)
    assert(!raw.includes(MAIL), `fuzz[${i}] echoed sentinel`)
    const got = raw ? JSON.parse(raw).verdict : 'ERR'
    if (got !== exp) minFailures.push({i, kind, exp, got})
    // Also verify OpenHands never emits GO on duplicate keys (20% of rounds)
    if (i % 5 === 0) {
      const ohOut = ohBridge.audit_openhands_jsonl('{"trajectory":[{"content":"' + MAIL + '","content":"ok"}]}', 6291456)
      assert(!ohOut.includes(MAIL), `oh fuzz[${i}] echoed`)
      const ohObj = JSON.parse(ohOut)
      assert(ohObj.dup_key_rows === 1 && ohObj.incomplete === true && ohObj.privacy_verdict !== 'GO', `oh fuzz[${i}] false GO`)
    }
    fuzzCount++
  }
  assert(minFailures.length === 0, `fuzz mismatches: ${JSON.stringify(minFailures.slice(0, 5))}`)

  console.log(JSON.stringify({
    ok: true,
    table_checks: tableChecks,
    targets: ['source', 'bundle'],
    fuzz_seed: 20261230,
    fuzz_objects: fuzzCount,
    false_go: 0,
    echo_count: 0,
  }))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

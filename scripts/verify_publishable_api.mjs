import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Stage A permanent parity suite asserting native MoonBit strict publishable APIs
// (`audit_publishable`, `stream_begin_publishable`, `b2_begin_publishable`) match
// `cli.mjs` and `audit_unified.mjs` 1:1 with ZERO raw sentinel echo and ZERO disk writes on error.
// Also verifies low-level `audit_provenance` remains backwards-compatible.

const assert = (c, m) => { if (!c) { console.error('PUBLISHABLE_API FAILED:', m); process.exit(1) } }
const m = await import(pathToFileURL(resolve('_build/js/release/build/cmd/bridge/bridge.js')))
const f = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8').trim()
const row = JSON.parse(f)
const mail = 'synthetic_review_marker@trace.invalid'

const CASES = [
  ['control', f, 'GO', 0],
  ['text', JSON.stringify({...row, turns: row.turns.map(t => ({...t, content: mail}))}), 'HOLD', 1],
  ['future', f.replace('"call_ids":["call_1"]', '"call_ids":["call_2"]'), 'HOLD', 1],
  ['dupKey', f.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call_ids":["call_1"]'), 'ERR', 2],
  ['extension', JSON.stringify({...row, extra: mail}), 'ERR', 2],
  ['id', JSON.stringify({...row, id: mail}), 'ERR', 2],
  ['tool', JSON.stringify({...row, turns: row.turns.map(t => ({...t, tool_calls: t.tool_calls?.map(c => ({...c, tool_name: mail}))}))}), 'ERR', 2],
  ['claim', f.replace('claim_a_baseline', mail), 'ERR', 2],
  ['call', f.replaceAll('call_1', mail), 'ERR', 2],
  ['unlinkedRef', JSON.stringify({...row, referenced_call_ids: [mail]}), 'ERR', 2],
  ['nestedArray', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 0 ? {...t, content: ['nested']} : t)}), 'ERR', 2],
  ['unknownNested', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 1 ? {...t, tool_calls: t.tool_calls.map(c => ({...c, unknown_ext: mail}))} : t)}), 'ERR', 2],
  ['cleanCustomIds', f.replace('demo_future_evidence_fixed', 'proj_alpha_01').replaceAll('call_1', 'step_a_1').replaceAll('call_2', 'step_b_2'), 'GO', 0],
  // Stage C: exact lexical integer validation, alias consistency, assistant-only citations
  ['int_1_0', f.replace('"turn_index":1', '"turn_index":1.0'), 'GO', 0],
  ['int_1e0', f.replace('"turn_index":1', '"turn_index":1e0'), 'GO', 0],
  ['int_1_00000000000000001', f.replace('"turn_index":1', '"turn_index":1.00000000000000001'), 'ERR', 2],
  ['int_1_5', f.replace('"turn_index":1', '"turn_index":1.5'), 'ERR', 2],
  ['int_neg1', f.replace('"turn_index":1', '"turn_index":-1'), 'ERR', 2],
  ['int_neg0', f.replace('"turn_index":1', '"turn_index":-0'), 'ERR', 2],
  ['int_overflow', f.replace('"turn_index":1', '"turn_index":2147483648'), 'ERR', 2],
  ['equalIdAlias', JSON.stringify({...row, trajectory_id: row.id}), 'GO', 0],
  ['conflictingIdAlias', JSON.stringify({...row, trajectory_id: 'other-id'}), 'ERR', 2],
  ['equalByteAlias', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 1 ? {...t, tool_calls: [{...t.tool_calls[0], reported_bytes: Buffer.byteLength(t.tool_calls[0].content), extracted_text_bytes: Buffer.byteLength(t.tool_calls[0].content)}]} : t)}), 'GO', 0],
  ['conflictingByteAlias', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 1 ? {...t, tool_calls: [{...t.tool_calls[0], reported_bytes: Buffer.byteLength(t.tool_calls[0].content), extracted_text_bytes: 1}]} : t)}), 'ERR', 2],
  ['userEmptyCitations', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 0 ? {...t, citations: []} : t)}), 'GO', 0],
  ['futureUserCitation', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 0 ? {...t, citations: [{claim_id: 'user_c', call_ids: ['call_2'], role: 'supporting'}]} : t)}), 'ERR', 2],
  ['userCitedCallIds', JSON.stringify({...row, turns: row.turns.map((t, i) => i === 0 ? {...t, cited_call_ids: ['call_1']} : t)}), 'ERR', 2],
]

const tmp = mkdtempSync(join(tmpdir(), 'tl-pub-api-'))
try {
  for (const [name, input, expTag, expExit] of CASES) {
    // 1. Native MoonBit Full
    const outF = m.audit_publishable(input)
    assert(!outF.includes(mail), `full echoed sentinel on ${name}`)
    const tagF = outF ? JSON.parse(outF).verdict : 'ERR'
    assert(tagF === expTag, `full/${name} expected ${expTag}, got ${tagF}`)

    // 2. Native MoonBit B1 (65,536)
    const h = m.stream_begin_publishable()
    let b1Err = ''
    for (let i = 0; i < input.length; i += 65536) {
      b1Err = m.stream_feed(h, input.slice(i, i + 65536))
      if (b1Err) break
    }
    const outB1 = b1Err ? '' : m.stream_finish(h)
    if (b1Err) m.stream_abort(h)
    assert(!b1Err.includes(mail) && !outB1.includes(mail), `B1 echoed sentinel on ${name}`)
    const tagB1 = outB1 ? JSON.parse(outB1).verdict : 'ERR'
    assert(tagB1 === expTag, `B1/${name} expected ${expTag}, got ${tagB1}`)

    // 3. Native MoonBit B2 (8,191 / 32,767)
    const u = m.b2_begin_publishable()
    let b2Err = ''
    for (let i = 0; i < input.length; i += 8191) {
      b2Err = m.b2_feed_pass1(u, input.slice(i, i + 8191))
      if (b2Err) break
    }
    if (!b2Err) b2Err = m.b2_begin_pass2(u)
    if (!b2Err) {
      for (let i = 0; i < input.length; i += 32767) {
        b2Err = m.b2_feed_pass2(u, input.slice(i, i + 32767))
        if (b2Err) break
      }
    }
    const outB2 = b2Err ? '' : m.b2_finish(u)
    if (b2Err) m.b2_abort(u)
    assert(!b2Err.includes(mail) && !outB2.includes(mail), `B2 echoed sentinel on ${name}`)
    const tagB2 = outB2 ? JSON.parse(outB2).verdict : 'ERR'
    assert(tagB2 === expTag, `B2/${name} expected ${expTag}, got ${tagB2}`)

    // 4. CLI & unified CLI exit codes match 1:1
    const rc = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '-'], {input, encoding: 'utf8'})
    assert(rc.status === expExit && !(rc.stdout + rc.stderr).includes(mail), `cli/${name} exit=${rc.status}, expected ${expExit}`)
    const ru = spawnSync(process.execPath, ['scripts/audit_unified.mjs', '--format', 'trajectlint', '-'], {input, encoding: 'utf8'})
    assert(ru.status === expExit && !(ru.stdout + ru.stderr).includes(mail), `unified/${name} exit=${ru.status}, expected ${expExit}`)

    // 5. --redact MUST NOT write output file on ERR
    if (expExit === 2) {
      const noFile = join(tmp, `never_${name}.jsonl`)
      const rr = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '-', '--redact', noFile], {input, encoding: 'utf8'})
      assert(rr.status === 2 && !existsSync(noFile), `--redact wrote file on ${name}`)
    }
  }

  // Verify low-level audit_provenance remains backwards-compatible (intentionally permissive on ext/id)
  const lowId = m.audit_provenance(JSON.stringify({...row, id: mail}), true)
  assert(lowId && JSON.parse(lowId).verdict === 'GO', 'low-level audit_provenance compat contract changed unexpectedly')

  // Verify B2 snapshot mismatch & abort return empty (zero usable stats)
  const uMismatch = m.b2_begin_publishable()
  assert(m.b2_feed_pass1(uMismatch, f) === '', 'p1 failed')
  assert(m.b2_begin_pass2(uMismatch) === '', 'begin_pass2 failed')
  assert(m.b2_feed_pass2(uMismatch, f.replace('paper A', 'paper X')) === '', 'p2 feed failed')
  assert(m.b2_finish(uMismatch) === '', 'snapshot mismatch must yield empty string')

  console.log(JSON.stringify({
    ok: true,
    cases_passed: CASES.length,
    modes: ['audit_publishable', 'stream_begin_publishable', 'b2_begin_publishable', 'cli', 'audit_unified'],
    low_level_compat_verified: true,
    snapshot_mismatch_rejected: true,
    zero_echo_verified: true,
  }))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

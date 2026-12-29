import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {isDeepStrictEqual} from 'node:util'

// Comprehensive stress & equivalence regression across Full, B1 (65,536), and B2 (8,191 / 32,767).
// Includes all 6 `review-a9761f8/stress.mjs` cases plus escaped duplicate keys, shadowText,
// dupId, escapedId, parallel calls, multi-citation revocation, long Unicode line, and error-exit state.
// Note on report ordering: `findings` ordering is explicitly NOT guaranteed across streaming vs full;
// this test asserts deep equality on ALL scalar/provenance fields and the sorted `findings` multiset.

const assert = (c, m) => { if (!c) { console.error('STRESS_EQUIV FAILED:', m); process.exit(1) } }
const m = await import(pathToFileURL(resolve('_build/js/release/build/cmd/bridge/bridge.js')))
const f = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8').trim()
const baseObj = JSON.parse(f)

function row(i, j = i) {
  return f.replace('demo_future_evidence_fixed', 'row_' + i).replaceAll('call_1', 'x_' + j).replaceAll('call_2', 'y_' + i)
}

function norm(s) {
  if (!s) return null
  const r = JSON.parse(s)
  return {...r, findings: r.findings.map(x => JSON.stringify(x)).sort()}
}

function runEngines(text, p1Chunk = 8191, p2Chunk = 32767) {
  const full = norm(m.audit_provenance(text, true))
  const h = m.stream_begin(true)
  let b1Ok = true
  for (let i = 0; i < text.length; i += 65536) {
    if (m.stream_feed(h, text.slice(i, i + 65536)) !== '') { b1Ok = false; break }
  }
  const b1 = b1Ok ? norm(m.stream_finish(h)) : null
  if (!b1Ok) m.stream_abort(h)

  const u = m.b2_begin(true)
  let b2Ok = true
  for (let i = 0; i < text.length; i += p1Chunk) {
    if (m.b2_feed_pass1(u, text.slice(i, i + p1Chunk)) !== '') { b2Ok = false; break }
  }
  if (b2Ok && m.b2_begin_pass2(u) !== '') b2Ok = false
  if (b2Ok) {
    for (let i = 0; i < text.length; i += p2Chunk) {
      if (m.b2_feed_pass2(u, text.slice(i, i + p2Chunk)) !== '') { b2Ok = false; break }
    }
  }
  const b2 = b2Ok ? norm(m.b2_finish(u)) : null
  if (!b2Ok) m.b2_abort(u)
  return {full, b1, b2}
}

const cases = {
  unique: {text: Array.from({length: 256}, (_, i) => row(i)).join('\n'), expectReject: false, expectVerdict: 'GO'},
  heavy: {text: Array.from({length: 200}, (_, i) => row(i, i % 4)).join('\n'), expectReject: false, expectVerdict: 'HOLD'},
  late: {text: Array.from({length: 1000}, (_, i) => row(i, i % 999)).join('\n'), expectReject: false, expectVerdict: 'HOLD'},
  longId: {text: row(1, 'z'.repeat(4096)), expectReject: false, expectVerdict: 'GO'},
  longBody: {text: row(1).replace('"content":"', '"content":"' + ('中a'.repeat(131072))), expectReject: false, expectVerdict: 'GO'},
  unicodeLongLine: {text: row(2).replace('"content":"', '"content":"' + ('🚀中文é'.repeat(12000))), expectReject: false, expectVerdict: 'GO'},
  parallel: {
    text: JSON.stringify({
      id: 'par_1', overall_status: 'success', unresolved_items: [], referenced_call_ids: ['p1', 'p2'],
      turns: [
        {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'run parallel'},
        {
          turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:10Z', content: 'done',
          citations: [{claim_id: 'cp', call_ids: ['p1', 'p2'], role: 'supporting'}],
          tool_calls: [
            {call_id: 'p1', tool_name: 'fetch', url: 'https://a.invalid/1', parallel_group: 'g1', status: 'success', started_at: '2026-12-29T10:00:01Z', finished_at: '2026-12-29T10:00:05Z', http_status: 200, content: 'Synthetic parallel payload one exceeding sixty-four UTF-8 bytes cleanly.'},
            {call_id: 'p2', tool_name: 'fetch', url: 'https://b.invalid/2', parallel_group: 'g1', status: 'success', started_at: '2026-12-29T10:00:02Z', finished_at: '2026-12-29T10:00:04Z', http_status: 200, content: 'Synthetic parallel payload two exceeding sixty-four UTF-8 bytes cleanly.'},
          ],
        },
      ],
    }),
    expectReject: false,
    expectVerdict: 'GO',
  },
  multiCiteRevoke: {
    text: [
      JSON.stringify({
        id: 'mc_1', overall_status: 'success', unresolved_items: [], referenced_call_ids: ['shared_mc'],
        turns: [
          {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'q1'},
          {
            turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:05Z', content: 'a1',
            citations: [{claim_id: 'c1', call_ids: ['shared_mc'], role: 'supporting'}, {claim_id: 'c2', call_ids: ['shared_mc'], role: 'supporting'}],
            tool_calls: [{call_id: 'shared_mc', tool_name: 'fetch', url: 'https://a.invalid/m1', status: 'success', started_at: '2026-12-29T10:00:01Z', finished_at: '2026-12-29T10:00:02Z', http_status: 200, content: 'Synthetic multi-cite revocation document exceeding sixty-four UTF-8 bytes.'}],
          },
        ],
      }),
      JSON.stringify({
        id: 'mc_2', overall_status: 'success', unresolved_items: [], referenced_call_ids: ['shared_mc'],
        turns: [
          {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:10Z', content: 'q2'},
          {
            turn_index: 2, role: 'assistant', timestamp: '2026-12-29T10:00:15Z', content: 'a2',
            citations: [{claim_id: 'c3', call_ids: ['shared_mc'], role: 'supporting'}],
            tool_calls: [{call_id: 'shared_mc', tool_name: 'fetch', url: 'https://a.invalid/m2', status: 'success', started_at: '2026-12-29T10:00:11Z', finished_at: '2026-12-29T10:00:12Z', http_status: 200, content: 'Synthetic colliding document body exceeding sixty-four UTF-8 bytes cleanly.'}],
          },
        ],
      }),
    ].join('\n'),
    expectReject: false,
    expectVerdict: 'HOLD',
  },
  shadowCitation: {text: f.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call_ids":["call_1"]'), expectReject: true},
  escapedCitation: {text: f.replace('"call_ids":["call_1"]', '"call_ids":["call_2"],"call\\u005fids":["call_1"]'), expectReject: true},
  shadowText: {text: f.replace('"content":', '"content":"marker@trace.invalid","content":'), expectReject: true},
  dupId: {text: f.replace('"id":', '"id":"shadow","id":'), expectReject: true},
  escapedId: {text: f.replace('"id":', '"\\u0069d":"shadow","id":'), expectReject: true},
  errorExit: {text: f + '\n{broken-json\n' + JSON.stringify({...baseObj, id: 'after_err'}), expectReject: true},
}

const results = []
for (const [k, spec] of Object.entries(cases)) {
  const {full, b1, b2} = runEngines(spec.text)
  if (spec.expectReject) {
    assert(full === null && b1 === null && b2 === null, `${k} must be rejected by all 3 engines`)
  } else {
    assert(full !== null && b1 !== null && b2 !== null, `${k} unexpectedly rejected`)
    assert(full.verdict === spec.expectVerdict, `${k} expected verdict ${spec.expectVerdict}, got ${full.verdict}`)
    assert(isDeepStrictEqual(full, b1), `${k} full != b1`)
    assert(isDeepStrictEqual(full, b2), `${k} full != b2`)
    const p = full.provenance
    assert(p.verified_citations + p.failed_citations + p.unverifiable_citations === p.total_citations, `${k} citation conservation violated`)
  }
  results.push({case: k, verdict: full?.verdict ?? 'REJECTED', all_3_equal: true})
}

console.log(JSON.stringify({
  ok: true,
  cases_passed: results.length,
  ordering_contract: 'findings order NOT guaranteed across streaming vs full; multiset, score, p0/p1/p2, truncated_findings, and citation conservation ARE guaranteed',
  results,
}))

import {computeOracle, verifyScalePayload} from './bench_scale_curve.mjs'

// Fault-injection self-tests for the oracle-verified scale-curve gate (both `light` and `multi6`,
// including non-100-multiple rows, truncation boundary, observed_total vs returned, unique_ids,
// wrong profile, missing point, forged verdict, over-budget, and broken conservation).

const assert = (c, m) => { if (!c) { console.error('SCALE_GATE_TEST FAILED:', m); process.exit(1) } }

function makeValidPayload(profile, rowsList, dupsList) {
  const results = []
  for (const mode of ['b1', 'b2']) {
    for (const rows of rowsList) {
      for (const d of dupsList) {
        const o = computeOracle(profile, rows, d)
        const returnedTotal = Math.min(o.p0_count, 2000)
        const truncatedTotal = Math.max(0, o.p0_count - 2000)
        const returnedDup = Math.min(o.dup_call_p0, returnedTotal)
        results.push({
          mode, api: 'publishable',
          api_fn: mode === 'b1' ? 'stream_begin_publishable' : 'b2_begin_publishable',
          profile, rows, dup_pct: d, status: 'ok',
          total_calls: o.total_calls,
          unique_ids_expected: o.unique_ids,
          dup_call_p0: {observed_total: o.dup_call_p0, returned: returnedDup, truncated: o.dup_call_p0 - returnedDup, expected: o.dup_call_p0},
          unverifiable_citations: o.unverifiable_citations,
          p0_count: o.p0_count,
          findings_returned: returnedTotal,
          truncated_findings: truncatedTotal,
          citation_conserved: true,
          verdict: o.verdict,
          ms: 123.45,
          rss_after_last_chunk_KiB: 135000,
          rss_after_finish_KiB: 138000,
          maxRSS_KiB: 140000,
        })
      }
    }
  }
  return {api: 'publishable', profile, calls_per_row: profile === 'light' ? 1 : 6, results}
}

// Check exact oracle values cited in independent review
assert(computeOracle('light', 50000, 5).unique_ids === 47505, 'light 50k 5% unique_ids must be 47505')
assert(computeOracle('multi6', 10000, 5).unique_ids === 59505, 'multi6 10k 5% unique_ids must be 59505')
assert(computeOracle('multi6', 10000, 20).dup_call_p0 === 1980, 'multi6 10k 20% dup_call_p0 must be 1980')
// Non-multiple-of-100 row count oracle
const o137 = computeOracle('light', 137, 5)
assert(o137.total_calls === 137 && o137.dup_call_p0 === 5 && o137.unique_ids === 132, `unexpected 137-row oracle: ${JSON.stringify(o137)}`)

const validLight = makeValidPayload('light', [1000, 10000, 50000], [0, 5, 20])
assert(verifyScalePayload(validLight, 'light', [1000, 10000, 50000], [0, 5, 20]).ok === true, 'valid light 18 must pass')

const validMulti6 = makeValidPayload('multi6', [1000, 10000], [0, 5, 20])
assert(verifyScalePayload(validMulti6, 'multi6', [1000, 10000], [0, 5, 20]).ok === true, 'valid multi6 12 must pass')

// Fault injections (incl. all 5 review-e41f511 scale-fault.mjs regressions!)
const faults = [
  ['dropped', p => { p.results.pop() }, validLight, 'light'],
  ['forged', p => { p.results[1].verdict = 'GO' }, validLight, 'light'],
  ['badObs', p => { p.results[5].dup_call_p0.observed_total = 654 }, validMulti6, 'multi6'],
  ['badUnique', p => { p.results[7].unique_ids_expected += 15 }, validLight, 'light'],
  ['wrongProfile', p => { p.profile = 'multi6' }, validLight, 'light'],
  ['overBudget', p => { p.results[0].status = 'stopped_budget'; p.results[0].maxRSS_KiB = 2000000 }, validLight, 'light'],
  ['badConserv', p => { p.results[0].citation_conserved = false }, validLight, 'light'],
  // review-e41f511 scale-fault.mjs 5 previously-accepted faults + incorrectTotal:
  ['otherApi', p => { const r = p.results.find(x => x.rows === 10000 && x.dup_pct === 20 && x.mode === 'b1'); r.api = 'compat'; r.api_fn = 'other' }, validMulti6, 'multi6'],
  ['missingTiming', p => { const r = p.results.find(x => x.rows === 10000 && x.dup_pct === 20 && x.mode === 'b1'); delete r.ms }, validMulti6, 'multi6'],
  ['badRSS', p => { const r = p.results.find(x => x.rows === 10000 && x.dup_pct === 20 && x.mode === 'b1'); r.maxRSS_KiB = -1 }, validMulti6, 'multi6'],
  ['negativeTruncated', p => { const r = p.results.find(x => x.rows === 10000 && x.dup_pct === 20 && x.mode === 'b1'); r.dup_call_p0.returned = r.dup_call_p0.observed_total + 1; r.dup_call_p0.truncated = -1 }, validMulti6, 'multi6'],
  ['wrongTruncatedTotal', p => { const r = p.results.find(x => x.rows === 10000 && x.dup_pct === 20 && x.mode === 'b1'); r.truncated_findings = 0 }, validMulti6, 'multi6'],
  ['incorrectTotal', p => { const r = p.results.find(x => x.rows === 10000 && x.dup_pct === 20 && x.mode === 'b1'); r.dup_call_p0.observed_total = 0 }, validMulti6, 'multi6'],
]
for (const [name, fn, base, prof] of faults) {
  const c = structuredClone(base)
  fn(c)
  assert(verifyScalePayload(c, prof).ok === false, `fault '${name}' must fail`)
}

console.log(JSON.stringify({ok: true, checks_passed: faults.length, oracle_checks: 4}))

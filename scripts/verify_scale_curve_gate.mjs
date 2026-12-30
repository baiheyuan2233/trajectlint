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
        const returnedDup = Math.min(o.dup_call_p0, returnedTotal)
        results.push({
          mode, profile, rows, dup_pct: d, status: 'ok',
          total_calls: o.total_calls,
          unique_ids_expected: o.unique_ids,
          dup_call_p0: {observed_total: o.dup_call_p0, returned: returnedDup, truncated: o.dup_call_p0 - returnedDup, expected: o.dup_call_p0},
          unverifiable_citations: o.unverifiable_citations,
          p0_count: o.p0_count,
          findings_returned: returnedTotal,
          citation_conserved: true,
          verdict: o.verdict,
          maxRSS_KiB: 140000,
        })
      }
    }
  }
  return {profile, results}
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

// Fault injections
const dropped = structuredClone(validLight); dropped.results.pop()
assert(verifyScalePayload(dropped, 'light').ok === false, 'dropped point must fail')

const forged = structuredClone(validLight); forged.results[1].verdict = 'GO'
assert(verifyScalePayload(forged, 'light').ok === false, 'forged verdict must fail')

const badObs = structuredClone(validMulti6); badObs.results[5].dup_call_p0.observed_total = 654
assert(verifyScalePayload(badObs, 'multi6').ok === false, 'truncated 654 disguised as observed_total must fail')

const badUnique = structuredClone(validLight); badUnique.results[7].unique_ids_expected += 15
assert(verifyScalePayload(badUnique, 'light').ok === false, 'off-by-15 unique_ids must fail')

const wrongProfile = structuredClone(validLight); wrongProfile.profile = 'multi6'
assert(verifyScalePayload(wrongProfile, 'light').ok === false, 'wrong profile must fail')

const overBudget = structuredClone(validLight); overBudget.results[0].status = 'stopped_budget'; overBudget.results[0].maxRSS_KiB = 2000000
assert(verifyScalePayload(overBudget, 'light').ok === false, 'over-budget must fail')

const badConserv = structuredClone(validLight); badConserv.results[0].citation_conserved = false
assert(verifyScalePayload(badConserv, 'light').ok === false, 'broken conservation must fail')

console.log(JSON.stringify({ok: true, checks_passed: 7, oracle_checks: 4}))

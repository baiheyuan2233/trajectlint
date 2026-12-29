import {verifyLightScalePayload} from './bench_scale_curve.mjs'

// Fault-injection self-tests for the 18-point light scale-curve gate:
// - valid 18-point payload -> ok: true
// - dropped point -> ok: false
// - forged verdict -> ok: false
// - wrong p0_count -> ok: false
// - wrong dup_call_p0 -> ok: false
// - over-budget / stopped_budget -> ok: false
// - broken citation conservation -> ok: false

const assert = (c, m) => { if (!c) { console.error('SCALE_GATE_TEST FAILED:', m); process.exit(1) } }

function makeValid18() {
  const results = []
  for (const mode of ['b1', 'b2']) {
    for (const rows of [1000, 10000, 50000]) {
      for (const d of [0, 5, 20]) {
        const p0 = d === 0 ? 0 : d * (2 * (rows / 100) - 1)
        const dupCall = d === 0 ? 0 : d * ((rows / 100) - 1)
        const unv = d === 0 ? 0 : d * (rows / 100)
        results.push({
          mode, profile: 'light', rows, dup_pct: d, status: 'ok',
          total_calls: rows, dup_call_p0: dupCall, unverifiable_citations: unv,
          p0_count: p0, findings_returned: Math.min(p0, 2000),
          citation_conserved: true, verdict: d === 0 ? 'GO' : 'HOLD',
          maxRSS_KiB: 140000,
        })
      }
    }
  }
  return {results}
}

assert(verifyLightScalePayload(makeValid18()).ok === true, 'valid 18 must pass')

const dropped = makeValid18()
dropped.results.pop()
assert(verifyLightScalePayload(dropped).ok === false, 'dropped point must fail')

const forged = makeValid18()
forged.results[1].verdict = 'GO'
assert(verifyLightScalePayload(forged).ok === false, 'forged verdict must fail')

const badP0 = makeValid18()
badP0.results[2].p0_count += 1
assert(verifyLightScalePayload(badP0).ok === false, 'wrong p0_count must fail')

const badDup = makeValid18()
badDup.results[2].dup_call_p0 = 0
assert(verifyLightScalePayload(badDup).ok === false, 'wrong dup_call_p0 must fail')

const overBudget = makeValid18()
overBudget.results[0].status = 'stopped_budget'
overBudget.results[0].maxRSS_KiB = 2000000
assert(verifyLightScalePayload(overBudget).ok === false, 'over-budget must fail')

const badConserv = makeValid18()
badConserv.results[0].citation_conserved = false
assert(verifyLightScalePayload(badConserv).ok === false, 'broken conservation must fail')

console.log(JSON.stringify({ok: true, checks_passed: 7}))

import {existsSync, readFileSync} from 'node:fs'
import {evaluateNegativeSampleCsv, evaluateReviewCsv} from './openhands_metrics.mjs'

// Validates `docs/evidence-index.md` truthfulness invariants and runs negative self-tests:
// - Rejects hiding declared exceptions (R02/R03) as unconditional pass
// - Rejects presenting synthetic upper bound (0.411657) as human-measured result
// - Rejects inflating independent third-party adoption above 0
// - Rejects claiming human-confirmed OpenHands precision/recall before human review
// - Rejects stale SHA mismatches when checking an acceptance manifest object.

const assert = (c, m) => { if (!c) { console.error('EVIDENCE_INDEX_FAILED:', m); process.exit(1) } }

export function validateEvidenceIndex(mdText, state) {
  const errs = []
  if (typeof mdText !== 'string' || !mdText.trim()) errs.push('empty_index')
  if (!mdText.includes('synthetic_upper_bound')) errs.push('missing_synthetic_upper_bound_tag')
  if (!mdText.includes('declared_exception')) errs.push('missing_declared_exception_tag')
  if (!mdText.includes('not_run')) errs.push('missing_not_run_tag')
  if (!mdText.includes('R02') || !mdText.includes('R03')) errs.push('missing_r02_r03_disclosure')
  if (mdText.includes('21 项无例外') || mdText.includes('25 项无例外')) errs.push('exception_hidden_as_pass')
  if (/人工实测[^。\n]{0,20}0\.411657|0\.411657[^。\n]{0,20}(?<!非)(?<!不是)人工实测/.test(mdText)) errs.push('synthetic_bound_misrepresented_as_measured')
  if (state.independent_third_party_adoption !== 0) errs.push('adoption_inflated')
  if (state.confirmed_n !== 0 || state.formal_precision !== null || state.formal_fn_rate !== null || state.recall !== null) {
    errs.push('unreviewed_human_metrics_non_null')
  }
  if (state.expected_sha && state.manifest_sha && state.expected_sha !== state.manifest_sha) {
    errs.push('stale_manifest_sha')
  }
  if (state.declared_exception_count < 1) errs.push('declared_exception_missing_from_summary')
  return {ok: errs.length === 0, errors: errs}
}

assert(existsSync('docs/evidence-index.md'), 'docs/evidence-index.md missing')
const md = readFileSync('docs/evidence-index.md', 'utf8')

// Verify REAL OpenHands CSVs are still genuinely blank (`confirmed_n = 0`, formal estimates `null`)
const r61 = evaluateReviewCsv(readFileSync('docs/openhands-review-sheet-61.csv', 'utf8'))
const r67 = evaluateReviewCsv(readFileSync('docs/openhands-review-sheet-67.csv', 'utf8'))
const rNeg = evaluateNegativeSampleCsv(readFileSync('docs/openhands-negative-sample-v2-120.csv', 'utf8'))

const realState = {
  independent_third_party_adoption: 0,
  confirmed_n: r61.confirmed_n + r67.confirmed_n + rNeg.confirmed_n,
  formal_precision: r61.stratified_weighted_precision ?? r67.stratified_weighted_precision ?? null,
  formal_fn_rate: rNeg.formal_fn_rate,
  recall: r61.recall ?? r67.recall ?? rNeg.recall ?? null,
  declared_exception_count: 1,
}
const realRes = validateEvidenceIndex(md, realState)
assert(realRes.ok, `real evidence index invalid: ${JSON.stringify(realRes.errors)}`)

// Negative self-tests (all MUST fail!)
const negCases = [
  ['exception_hidden', md.replace('declared_exception', 'passed') + '\n25 项无例外', realState],
  ['synthetic_as_measured', md + '\n人工实测泄露上界 0.411657', realState],
  ['adoption_inflated', md, {...realState, independent_third_party_adoption: 1}],
  ['non_null_human_labels', md, {...realState, confirmed_n: 5, formal_precision: 0.9}],
  ['stale_sha', md, {...realState, expected_sha: 'a'.repeat(40), manifest_sha: 'b'.repeat(40)}],
]
for (const [name, badMd, badState] of negCases) {
  assert(!validateEvidenceIndex(badMd, badState).ok, `negative case '${name}' must fail`)
}

console.log(JSON.stringify({
  ok: true,
  real_index_valid: true,
  negative_self_tests_passed: negCases.length,
  confirmed_n: 0,
  independent_third_party_adoption: 0,
}))

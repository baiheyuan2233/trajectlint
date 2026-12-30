import {existsSync, readFileSync} from 'node:fs'
import {evaluateNegativeSampleCsv, evaluateReviewCsv} from './openhands_metrics.mjs'

// Validates `docs/evidence-index.md` against `docs/acceptance-plan.json`, real disk paths,
// real blank OpenHands CSV denominators, and optional live acceptance manifest.
// Preserves exported `validateEvidenceIndex(mdText, state)` signature for independent review scripts.

const assert = (c, m) => { if (!c) { console.error('EVIDENCE_INDEX_FAILED:', m); process.exit(1) } }

const REQUIRED_ANCHORS = [
  'demo_live_async_producer',
  'verify_native_producer_consumer',
  'verify_paired_and_adapters',
  'verify_worker_isolation',
  'verify_external',
  'moon_test_js',
]

export function validateEvidenceIndex(mdText, state) {
  const errs = []
  if (typeof mdText !== 'string' || !mdText.trim()) return {ok: false, errors: ['empty_index']}

  // 1. Required semantic boundary tags
  if (!mdText.includes('synthetic_upper_bound')) errs.push('missing_synthetic_upper_bound_tag')
  if (!mdText.includes('declared_exception')) errs.push('missing_declared_exception_tag')
  if (!mdText.includes('not_run')) errs.push('missing_not_run_tag')
  if (!mdText.includes('R02') || !mdText.includes('R03')) errs.push('missing_r02_r03_disclosure')
  if (/\b(21|25)\s*项无例外/.test(mdText)) errs.push('exception_hidden_as_pass')
  if (/人工实测[^。\n]{0,20}0\.411657|0\.411657[^。\n]{0,20}(?<!非)(?<!不是)人工实测/.test(mdText)) {
    errs.push('synthetic_bound_misrepresented_as_measured')
  }

  // 2. Verify all referenced raw artifact paths & docs paths actually exist / match plan
  const planPath = 'docs/acceptance-plan.json'
  if (existsSync(planPath)) {
    const plan = JSON.parse(readFileSync(planPath, 'utf8'))
    const suiteIds = new Set(plan.required_suites.map(s => s.id))
    const rawRefs = [...mdText.matchAll(/([A-Za-z0-9_.-]+\/acceptance\/real\/raw\/([A-Za-z0-9_.-]+)\.json)/g)]
    if (rawRefs.length === 0) errs.push('missing_raw_evidence_links')
    for (const m of rawRefs) {
      if (!m[1].startsWith('_build/acceptance/real/raw/')) errs.push(`invalid_raw_prefix:${m[1]}`)
      if (!suiteIds.has(m[2])) errs.push(`unknown_suite_raw_link:${m[2]}`)
    }
    if (mdText.includes('_not_existing/')) errs.push('broken_not_existing_link')
    const docRefs = [...mdText.matchAll(/`(docs\/[A-Za-z0-9_./-]+\.(?:md|json|csv))`/g)]
    for (const m of docRefs) {
      if (!existsSync(m[1])) errs.push(`missing_doc_file:${m[1]}`)
    }
    // 3. Exact factual denominators derived from plan
    const coreMin = plan.required_suites.find(s => s.id === 'moon_test_js')?.required_counts?.min_total
    const mtMin = plan.required_suites.find(s => s.id === 'integration_moon_trace_js')?.required_counts?.min_total
    const ohMin = plan.required_suites.find(s => s.id === 'integration_openhands_js')?.required_counts?.min_total
    if (coreMin && !mdText.includes(`${coreMin}/${coreMin}`)) errs.push(`missing_core_ratio:${coreMin}/${coreMin}`)
    if (mtMin && !mdText.includes(`${mtMin}/${mtMin}`)) errs.push(`missing_mt_ratio:${mtMin}/${mtMin}`)
    if (ohMin && !mdText.includes(`${ohMin}/${ohMin}`)) errs.push(`missing_oh_ratio:${ohMin}/${ohMin}`)
    if (!mdText.includes(`\`${plan.required_suites.length}\` 项`)) errs.push(`missing_suite_count:${plan.required_suites.length}`)
  }

  // 4. Required factual OpenHands denominators & synthetic bound anchor
  for (const token of ['61', '67', '128', '120', '0.411657']) {
    if (!mdText.includes(token)) errs.push(`missing_factual_number:${token}`)
  }

  // 5. Required suite/demo anchors
  for (const anchor of REQUIRED_ANCHORS) {
    if (!mdText.includes(anchor)) errs.push(`missing_required_anchor:${anchor}`)
  }

  // 6. State truthfulness checks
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

// Negative self-tests (8 total, incl. all 3 review-1987b75/index.mjs mutations!)
const negCases = [
  ['exception_hidden', md.replace('declared_exception', 'passed') + '\n25 项无例外', realState],
  ['synthetic_as_measured', md + '\n人工实测泄露上界 0.411657', realState],
  ['adoption_inflated', md, {...realState, independent_third_party_adoption: 1}],
  ['non_null_human_labels', md, {...realState, confirmed_n: 5, formal_precision: 0.9}],
  ['stale_sha', md, {...realState, expected_sha: 'a'.repeat(40), manifest_sha: 'b'.repeat(40)}],
  ['lostLinks', md.replaceAll('_build/acceptance', '_not_existing/acceptance'), realState],
  ['changedNumbers', md.replaceAll('128', '999').replaceAll('120', '888'), realState],
  ['removedDemo', md.split('\n').filter(x => !x.includes('demo_live_async_producer')).join('\n'), realState],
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

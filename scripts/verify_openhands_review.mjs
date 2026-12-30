import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {evaluateNegativeSampleCsv, evaluateReviewCsv, exactHypergeomBounds} from './openhands_metrics.mjs'

// Unit & contract tests for OpenHands dual-window (61 + 67 = 128 items) stratified review importer
// and local preview helper (synthetic inputs only — zero third-party text).

const assert = (c, m) => { if (!c) { console.error('OH_REVIEW_TEST FAILED:', m); process.exit(1) } }
const mustThrow = (fn, label) => {
  let threw = false
  try { fn() } catch { threw = true }
  assert(threw, `${label} must be rejected`)
}

// 1. Real blank 61-item (0..31) & 67-item (32..63) sheets MUST return confirmed_n=0, formal precision=null
const sheet61 = readFileSync('docs/openhands-review-sheet-61.csv', 'utf8')
const r61 = evaluateReviewCsv(sheet61)
assert(r61.window === '0..31' && r61.total_rows === 61 && r61.confirmed_n === 0 && r61.stratified_weighted_precision === null && r61.recall === null, 'blank 61 failed')

const sheet67 = readFileSync('docs/openhands-review-sheet-67.csv', 'utf8')
const r67 = evaluateReviewCsv(sheet67)
assert(r67.window === '32..63' && r67.total_rows === 67 && r67.confirmed_n === 0 && r67.stratified_weighted_precision === null && r67.recall === null, 'blank 67 failed')

// 2. Reject only-one, fake-leaf, cross-window mix, weight tamper, dropped stratum, duplicate, bad enum
const lines61 = sheet61.replace(/^\uFEFF/, '').trim().split(/\r?\n/)
const lines67 = sheet67.replace(/^\uFEFF/, '').trim().split(/\r?\n/)
const one = lines61[1].split(','); one[5] = one[6] = 'TP'
mustThrow(() => evaluateReviewCsv([lines61[0], one.join(',')].join('\n'), 'expected', {}), 'only-one')
mustThrow(() => evaluateReviewCsv([lines61[0], ['99999999', ...one.slice(1)].join(',')].join('\n'), 'expected', {}), 'fake-leaf')
mustThrow(() => evaluateReviewCsv([...lines61, lines67[1]].join('\n'), null, {window: '0..31'}), 'cross-window mix')
mustThrow(() => evaluateReviewCsv(sheet67, null, {window: '0..31'}), 'wrong window declaration')
const tampered = [...lines61]; const tc = tampered[1].split(','); tc[3] = '999'; tampered[1] = tc.join(',')
mustThrow(() => evaluateReviewCsv(tampered.join('\n')), 'weight tamper')
mustThrow(() => evaluateReviewCsv(lines61.slice(0, -1).join('\n')), 'dropped row')
mustThrow(() => evaluateReviewCsv([lines61[0], lines61[1], lines61[1]].join('\n')), 'duplicate leaf')
const badEnum = [...lines61]; const ec = badEnum[1].split(','); ec[5] = 'BOGUS'; badEnum[1] = ec.join(',')
mustThrow(() => evaluateReviewCsv(badEnum.join('\n')), 'invalid enum')

// 3. Synthetic dual-reviewer rules & stratified 0.625 weighted precision
const synRows = [
  {leaf: 1, field: 'content', category: 'IP', stratum_n: 10, sample_n: 2},
  {leaf: 2, field: 'content', category: 'IP', stratum_n: 10, sample_n: 2},
  {leaf: 3, field: 'extras', category: 'EMAIL', stratum_n: 30, sample_n: 2},
  {leaf: 4, field: 'extras', category: 'EMAIL', stratum_n: 30, sample_n: 2},
]
const hdr = 'leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code'
const synFull = [
  hdr,
  '1,content,IP,10,2,TP,TP,,',
  '2,content,IP,10,2,TP,TP,,',
  '3,extras,EMAIL,30,2,TP,FP,TP,adjudicated',
  '4,extras,EMAIL,30,2,FP,FP,,public_doc',
].join('\n')
const rSyn = evaluateReviewCsv(synFull, null, {allowSyntheticCatalog: true, expectedSample: synRows})
assert(rSyn.confirmed_n === 4 && rSyn.dual_agreed_n === 3 && rSyn.adjudicated_n === 1 && rSyn.stratified_weighted_precision === 0.625 && rSyn.recall === null,
  `expected synthetic 0.625, got ${JSON.stringify(rSyn)}`)

// 4. Single-reviewer-only & disagreement -> formal precision MUST be null!
const synSingle = [
  hdr,
  '1,content,IP,10,2,TP,,,',
  '2,content,IP,10,2,TP,TP,,',
  '3,extras,EMAIL,30,2,TP,FP,,',
  '4,extras,EMAIL,30,2,,,,',
].join('\n')
const rSingle = evaluateReviewCsv(synSingle, null, {allowSyntheticCatalog: true, expectedSample: synRows})
assert(rSingle.confirmed_n === 1 && rSingle.single_reviewer_n === 1 && rSingle.pending_adjudication === 1 && rSingle.unreviewed_n === 1 && rSingle.stratified_weighted_precision === null,
  `single/pending/unreviewed must keep formal precision null: ${JSON.stringify(rSingle)}`)
assert(rSingle.exploratory_partial_precision?.is_formal === false && rSingle.exploratory_partial_precision.covered_strata === 1, 'exploratory metadata wrong')

// 5. Local preview helper: reject cache hash mismatch + locate hit far past char 240
const dir = mkdtempSync(join(tmpdir(), 'tl-prev-test-'))
try {
  const synthText = 'A'.repeat(400) + ' contact user@corp.invalid now ' + 'B'.repeat(50)
  const payload = Buffer.from(JSON.stringify([{trajectory: [{content: synthText}]}]), 'utf8')
  const sha = createHash('sha256').update(payload).digest('hex')
  const cacheFile = join(dir, 'synth.json')
  writeFileSync(cacheFile, payload)

  const badSha = spawnSync('python', ['scripts/openhands_local_review.py', '--window', '0..31', '--interactive', '--leaf', '1', '--cache-file', cacheFile, '--allow-non-tty-test'], {encoding: 'utf8'})
  assert(badSha.status !== 0, 'preview must reject SHA mismatch')

  const okPrev = spawnSync('python', ['scripts/openhands_local_review.py', '--window', '0..31', '--interactive', '--leaf', '1', '--cache-file', cacheFile, '--expected-sha256', sha, '--allow-non-tty-test'], {encoding: 'utf8'})
  assert(okPrev.status === 0 && okPrev.stdout.includes('user@corp.invalid') && okPrev.stdout.includes('offset=409'),
    `preview must center on hit past char 240: exit=${okPrev.status} out=${okPrev.stdout} err=${okPrev.stderr}`)
} finally {
  rmSync(dir, {recursive: true, force: true})
}

// 6. Negative-sample (120 unchanged items) contract validation — strictly separate from 128 hit samples
const negSheet = readFileSync('docs/openhands-negative-sample-120.csv', 'utf8')
const rNeg = evaluateNegativeSampleCsv(negSheet)
assert(rNeg.total_rows === 120 && rNeg.confirmed_n === 0 && rNeg.formal_fn_rate === null && rNeg.recall === null && !rNeg.is_synthetic_catalog,
  `blank 120 negative sheet failed: ${JSON.stringify(rNeg)}`)

const negLines = negSheet.replace(/^\uFEFF/, '').trim().split(/\r?\n/)
mustThrow(() => evaluateNegativeSampleCsv(negLines.slice(0, -1).join('\n')), 'neg dropped row')
const negTamper = [...negLines]; const ntc = negTamper[1].split(','); ntc[4] = '999999'; negTamper[1] = ntc.join(',')
mustThrow(() => evaluateNegativeSampleCsv(negTamper.join('\n')), 'neg weight tamper')
mustThrow(() => evaluateNegativeSampleCsv(sheet61), 'hit sheet passed to negative importer')
mustThrow(() => evaluateReviewCsv(negSheet), 'negative sheet passed to hit importer')

// Aggregate preview helper on negative sample sheet MUST emit 60 items for 0..31 and zero raw text
const negPrev = spawnSync('python', ['scripts/openhands_local_review.py', '--window', '0..31', '--sheet', 'docs/openhands-negative-sample-120.csv'], {encoding: 'utf8'})
assert(negPrev.status === 0, `neg preview exit=${negPrev.status} err=${negPrev.stderr}`)
const negPrevObj = JSON.parse(negPrev.stdout)
assert(negPrevObj.total_items === 60 && negPrevObj.window === '0..31', `neg preview wrong: ${negPrev.stdout}`)

// 7. v2 full-coverage negative sample (zero empty strata across all 19 strata) & synthetic HT CI
const negV2Sheet = readFileSync('docs/openhands-negative-sample-v2-120.csv', 'utf8')
const rNegV2 = evaluateNegativeSampleCsv(negV2Sheet)
assert(rNegV2.version === 'v2' && rNegV2.total_rows === 120 && rNegV2.strata_count === 19 && rNegV2.confirmed_n === 0 && rNegV2.formal_fn_rate === null && rNegV2.recall === null,
  `blank v2 negative sheet failed: ${JSON.stringify(rNegV2)}`)
const negV2Lines = negV2Sheet.replace(/^\uFEFF/, '').trim().split(/\r?\n/)
const negV2BadProb = [...negV2Lines]; const vpc = negV2BadProb[1].split(','); vpc[6] = '99'; negV2BadProb[1] = vpc.join(',')
mustThrow(() => evaluateNegativeSampleCsv(negV2BadProb.join('\n')), 'v2 rational prob tamper')
mustThrow(() => evaluateNegativeSampleCsv([...negV2Lines, negLines[1]].join('\n')), 'v1+v2 merge refused')
const negV2MissingStratum = negV2Lines.filter((l, i) => i === 0 || !l.includes(',>160KiB,'))
mustThrow(() => evaluateNegativeSampleCsv(negV2MissingStratum.join('\n')), 'v2 missing stratum refused')

// Synthetic-only v2 weighted Horvitz-Thompson FN rate + uncertainty interval check
const synNegHdr = 'window,leaf,field,length_bucket,stratum_n,sample_n,inclusion_prob_num,inclusion_prob_den,inclusion_prob,reviewer_a,reviewer_b,final_label,reason_code'
const synNegMeta = [
  {window: '0..31', leaf: 1, field: 'content', length_bucket: '<1KiB', stratum_n: 100, sample_n: 2, inclusion_prob_num: 2, inclusion_prob_den: 100, inclusion_prob: 0.02},
  {window: '0..31', leaf: 2, field: 'content', length_bucket: '<1KiB', stratum_n: 100, sample_n: 2, inclusion_prob_num: 2, inclusion_prob_den: 100, inclusion_prob: 0.02},
  {window: '0..31', leaf: 3, field: 'extras', length_bucket: '>160KiB', stratum_n: 10, sample_n: 2, inclusion_prob_num: 2, inclusion_prob_den: 10, inclusion_prob: 0.2},
  {window: '0..31', leaf: 4, field: 'extras', length_bucket: '>160KiB', stratum_n: 10, sample_n: 2, inclusion_prob_num: 2, inclusion_prob_den: 10, inclusion_prob: 0.2},
]
const synNegCsv = [
  synNegHdr,
  '0..31,1,content,<1KiB,100,2,2,100,0.02,CLEAN,CLEAN,,',
  '0..31,2,content,<1KiB,100,2,2,100,0.02,FN_LEAK,CLEAN,CLEAN,adjudicated',
  '0..31,3,extras,>160KiB,10,2,2,10,0.2,FN_LEAK,FN_LEAK,,',
  '0..31,4,extras,>160KiB,10,2,2,10,0.2,CLEAN,CLEAN,,',
].join('\n')
const rSynNeg = evaluateNegativeSampleCsv(synNegCsv, {allowSyntheticCatalog: true, expectedSample: synNegMeta})
// Expected leak rate: (100 * 0 + 10 * 0.5) / 110 = 5/110 = 0.045455
assert(rSynNeg.confirmed_n === 4 && Math.abs(rSynNeg.unchanged_leak_rate - 0.045455) < 1e-5 && rSynNeg.ci_method === 'bonferroni_exact_hypergeometric_95' && Array.isArray(rSynNeg.formal_fn_ci95) && rSynNeg.formal_fn_ci95[0] <= rSynNeg.unchanged_leak_rate && rSynNeg.formal_fn_ci95[1] >= rSynNeg.unchanged_leak_rate && rSynNeg.recall === null,
  `synthetic v2 exact hypergeom estimate wrong: ${JSON.stringify(rSynNeg)}`)

// 8. Stage B edge-case guards: non-binary labels (oneBinary / oneUnclear), v1 refusal,
//    all-clean non-degenerate upper bound, all-leak non-degenerate lower bound,
//    singleton stratum, full census exact CI, and exhaustive small stratified coverage proof.
const buildAll = (csvText, fn) => {
  const [hdr, ...rows] = csvText.replace(/^\uFEFF/, '').trim().split(/\r?\n/)
  return [hdr, ...rows.map((s, i) => {
    const c = s.split(',')
    const lbl = fn(i)
    c.splice(-4, 4, lbl, lbl, '', '')
    return c.join(',')
  })].join('\n')
}
// Hit sheet: 1 TP + 60 UNCLEAR -> MUST be null (never precision=1!)
const hitOneBin = evaluateReviewCsv(buildAll(sheet61, i => i === 0 ? 'TP' : 'UNCLEAR'))
assert(hitOneBin.stratified_weighted_precision === null && hitOneBin.formal_null_reason === 'non_binary_labels_present' && hitOneBin.non_binary_n === 60 && hitOneBin.binary_judged_n === 1, 'hit oneBinary must be null')
// v1 negative: even all-CLEAN -> MUST refuse full-population estimate!
const v1AllClean = evaluateNegativeSampleCsv(buildAll(negSheet, () => 'CLEAN'))
assert(v1AllClean.unchanged_leak_rate === null && v1AllClean.formal_fn_ci95 === null && v1AllClean.formal_null_reason === 'v1_has_zero_sampled_strata_cannot_estimate_full_population', 'v1 must refuse full-population estimate')
// v2 negative: oneBinary / oneUnclear -> null; all-CLEAN -> rate 0 with ci[1] > 0 (NEVER [0,0]!); all-FN_LEAK -> ci[0] < 1
const v2OneBin = evaluateNegativeSampleCsv(buildAll(negV2Sheet, i => i === 0 ? 'CLEAN' : 'UNCLEAR'))
assert(v2OneBin.unchanged_leak_rate === null && v2OneBin.formal_fn_ci95 === null && v2OneBin.formal_null_reason === 'non_binary_labels_present', 'v2 oneBinary must be null')
const v2AllClean = evaluateNegativeSampleCsv(buildAll(negV2Sheet, () => 'CLEAN'))
assert(v2AllClean.unchanged_leak_rate === 0 && v2AllClean.formal_fn_ci95[0] === 0 && v2AllClean.formal_fn_ci95[1] > 0 && v2AllClean.deterministic_bounds[1] > 0, `v2 all-clean must have non-degenerate upper bound: ${JSON.stringify(v2AllClean.formal_fn_ci95)}`)
const v2AllLeak = evaluateNegativeSampleCsv(buildAll(negV2Sheet, () => 'FN_LEAK'))
assert(v2AllLeak.unchanged_leak_rate === 1 && v2AllLeak.formal_fn_ci95[0] < 1 && v2AllLeak.formal_fn_ci95[1] === 1, 'v2 all-leak must have non-degenerate lower bound')

// Singleton stratum & full census
const synCensusMeta = [
  {window: '0..31', leaf: 1, field: 'content', length_bucket: '<1KiB', stratum_n: 1, sample_n: 1, inclusion_prob_num: 1, inclusion_prob_den: 1, inclusion_prob: 1},
  {window: '0..31', leaf: 2, field: 'extras', length_bucket: '>160KiB', stratum_n: 1, sample_n: 1, inclusion_prob_num: 1, inclusion_prob_den: 1, inclusion_prob: 1},
]
const synCensusCsv = [
  synNegHdr,
  '0..31,1,content,<1KiB,1,1,1,1,1,FN_LEAK,FN_LEAK,,',
  '0..31,2,extras,>160KiB,1,1,1,1,1,CLEAN,CLEAN,,',
].join('\n')
const rCensus = evaluateNegativeSampleCsv(synCensusCsv, {allowSyntheticCatalog: true, expectedSample: synCensusMeta})
assert(rCensus.ci_method === 'exact_census' && rCensus.unchanged_leak_rate === 0.5 && rCensus.formal_fn_ci95[0] === 0.5 && rCensus.formal_fn_ci95[1] === 0.5, 'census exact CI failed')

// Exhaustive small stratified population coverage verification (2 strata: N1=6,n1=3; N2=5,n2=3)
// Across EVERY possible true leak count (K1, K2), exact Bonferroni hypergeometric 95% CI MUST cover >= 95%!
function choose(n, k) { if (k < 0 || k > n) return 0; let r = 1; for (let i = 1; i <= k; i++) r = r * (n - k + i) / i; return r }
const N1 = 6, n1 = 3, N2 = 5, n2 = 3, alphaH = 0.05 / 2
let minCov = 1
for (let K1 = 0; K1 <= N1; K1++) {
  for (let K2 = 0; K2 <= N2; K2++) {
    let cov = 0
    for (let x1 = Math.max(0, n1 - (N1 - K1)); x1 <= Math.min(n1, K1); x1++) {
      const p1 = (choose(K1, x1) * choose(N1 - K1, n1 - x1)) / choose(N1, n1)
      const [L1, U1] = exactHypergeomBounds(N1, n1, x1, alphaH)
      for (let x2 = Math.max(0, n2 - (N2 - K2)); x2 <= Math.min(n2, K2); x2++) {
        const p2 = (choose(K2, x2) * choose(N2 - K2, n2 - x2)) / choose(N2, n2)
        const [L2, U2] = exactHypergeomBounds(N2, n2, x2, alphaH)
        if (L1 + L2 <= K1 + K2 && K1 + K2 <= U1 + U2) cov += p1 * p2
      }
    }
    if (cov < minCov) minCov = cov
  }
}
assert(minCov >= 0.95 - 1e-12, `Bonferroni hypergeometric coverage below 95%: ${minCov}`)

// Exact rational tie-boundary cases identified by independent review (strict tail > alpha/2):
// (40,1,0) -> [0,38], (40,1,1) -> [2,40], (40,39,0) -> [0,0], (40,39,39) -> [40,40]
const tieCases = [
  [40, 1, 0, [0, 38]],
  [40, 1, 1, [2, 40]],
  [40, 39, 0, [0, 0]],
  [40, 39, 39, [40, 40]],
]
for (const [N, n, x, exp] of tieCases) {
  const got = exactHypergeomBounds(N, n, x, 0.05)
  assert(got[0] === exp[0] && got[1] === exp[1], `tie case (${N},${n},${x}) expected ${JSON.stringify(exp)}, got ${JSON.stringify(got)}`)
}

// v2 aggregate viewer check (0..31 = 60 items, zero raw text)
const negV2Prev = spawnSync('python', ['scripts/openhands_local_review.py', '--window', '0..31', '--sheet', 'docs/openhands-negative-sample-v2-120.csv'], {encoding: 'utf8'})
assert(negV2Prev.status === 0 && JSON.parse(negV2Prev.stdout).total_items === 60, `v2 aggregate viewer failed: ${negV2Prev.stdout}`)

console.log(JSON.stringify({
  ok: true,
  synthetic: true,
  checks_passed: 35,
  blank_0_31: 61,
  blank_32_63: 67,
  total_review_items: 128,
  negative_v1_items: 120,
  negative_v2_items: 120,
  negative_v2_strata: 19,
  v2_all_clean_ci95: v2AllClean.formal_fn_ci95,
  exhaustive_min_ci_coverage: Number(minCov.toFixed(6)),
  weighted_precision_demo: 0.625,
  synthetic_leak_rate_demo: rSynNeg.unchanged_leak_rate,
}))

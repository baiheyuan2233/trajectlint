import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {evaluateNegativeSampleCsv, evaluateReviewCsv} from './openhands_metrics.mjs'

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
// Expected HT FN rate: (100 * 0 + 10 * 0.5) / 110 = 5/110 = 0.045455
assert(rSynNeg.confirmed_n === 4 && Math.abs(rSynNeg.formal_fn_rate - 0.045455) < 1e-5 && rSynNeg.formal_fn_se > 0 && Array.isArray(rSynNeg.formal_fn_ci95) && rSynNeg.recall === null,
  `synthetic v2 HT estimate wrong: ${JSON.stringify(rSynNeg)}`)

// v2 aggregate viewer check (0..31 = 60 items, zero raw text)
const negV2Prev = spawnSync('python', ['scripts/openhands_local_review.py', '--window', '0..31', '--sheet', 'docs/openhands-negative-sample-v2-120.csv'], {encoding: 'utf8'})
assert(negV2Prev.status === 0 && JSON.parse(negV2Prev.stdout).total_items === 60, `v2 aggregate viewer failed: ${negV2Prev.stdout}`)

console.log(JSON.stringify({ok: true, checks_passed: 24, blank_0_31: 61, blank_32_63: 67, total_review_items: 128, negative_v1_items: 120, negative_v2_items: 120, negative_v2_strata: 19, weighted_precision_demo: 0.625, synthetic_fn_rate_demo: rSynNeg.formal_fn_rate}))

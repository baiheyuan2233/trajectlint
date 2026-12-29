import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {evaluateReviewCsv} from './openhands_metrics.mjs'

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

console.log(JSON.stringify({ok: true, checks_passed: 12, blank_0_31: 61, blank_32_63: 67, total_review_items: 128, weighted_precision_demo: 0.625}))

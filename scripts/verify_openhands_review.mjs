import {readFileSync} from 'node:fs'
import {evaluateReviewCsv} from './openhands_metrics.mjs'

// Synthetic unit tests for OpenHands 61-item stratified review importer & weighted estimator.
const assert = (c, m) => { if (!c) { console.error('OH_REVIEW_TEST FAILED:', m); process.exit(1) } }

// 1. Real blank 61-item review sheet MUST report reviewed_n=0 and precision=null
const realSheet = readFileSync('docs/openhands-review-sheet-61.csv', 'utf8')
const rBlank = evaluateReviewCsv(realSheet)
assert(rBlank.total_rows === 61 && rBlank.reviewed_n === 0 && rBlank.stratified_weighted_precision === null && rBlank.recall === null, 'blank sheet check failed')

// 2. Synthetic stratified TP/FP weighted estimate:
// Stratum A (N=10, n=2): 2 TP, 0 FP -> weighted TP=10, denom=10
// Stratum B (N=30, n=2): 1 TP, 1 FP -> weighted TP=15, denom=30
// Overall stratified precision = 25 / 40 = 0.625 (NOT naive 3/4 = 0.75!)
const synCsv = [
  'leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code',
  '1,content,IP,10,2,TP,TP,TP,',
  '2,content,IP,10,2,TP,TP,TP,',
  '3,extras,EMAIL,30,2,TP,TP,TP,',
  '4,extras,EMAIL,30,2,FP,FP,FP,public_doc',
].join('\n')
const rSyn = evaluateReviewCsv(synCsv)
assert(rSyn.reviewed_n === 4 && rSyn.stratified_weighted_precision === 0.625 && rSyn.recall === null, `expected 0.625, got ${rSyn.stratified_weighted_precision}`)

// 3. Reviewer disagreement without final_label -> pending_adjudication
const disCsv = [
  'leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code',
  '1,content,IP,1,1,TP,FP,,',
].join('\n')
const rDis = evaluateReviewCsv(disCsv)
assert(rDis.pending_adjudication === 1 && rDis.reviewed_n === 0 && rDis.stratified_weighted_precision === null, 'disagreement must stay pending')

// 4. Duplicate leaf & invalid enum MUST throw
let threwDup = false
try { evaluateReviewCsv([
  'leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code',
  '1,content,IP,1,1,TP,TP,TP,',
  '1,content,IP,1,1,TP,TP,TP,',
].join('\n')) } catch { threwDup = true }
assert(threwDup, 'duplicate leaf must be rejected')

let threwEnum = false
try { evaluateReviewCsv([
  'leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code',
  '1,content,IP,1,1,BOGUS,BOGUS,BOGUS,',
].join('\n')) } catch { threwEnum = true }
assert(threwEnum, 'invalid enum must be rejected')

console.log(JSON.stringify({ok: true, checks_passed: 5, blank_rows: rBlank.total_rows, weighted_precision_demo: rSyn.stratified_weighted_precision}))

import {readFileSync} from 'node:fs'

// Imports a local OpenHands stratified review CSV (leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code)
// Validates unique leaf IDs, complete rows, allowed enums, flags reviewer disagreements pending adjudication,
// and computes stratified (N_h / n_h) weighted precision strictly WITHOUT naive averaging or hit-only recall!

const ALLOWED = new Set(['', 'TP', 'FP', 'MIXED', 'UNCLEAR', 'OUT_OF_SCOPE'])

function parseCsvLine(line) {
  const out = []
  let cur = ''
  let inQ = false
  for (let i = 0; i < line.length; i++) {
    const c = line[i]
    if (c === '"') {
      if (inQ && line[i + 1] === '"') { cur += '"'; i++ }
      else inQ = !inQ
    } else if (c === ',' && !inQ) {
      out.push(cur); cur = ''
    } else {
      cur += c
    }
  }
  out.push(cur)
  return out
}

export function evaluateReviewCsv(csvText, expectedDigest = null, meta = {}) {
  if (expectedDigest && meta.digest && expectedDigest !== meta.digest) {
    throw new Error('revision/digest mismatch')
  }
  const lines = csvText.replace(/^\uFEFF/, '').split(/\r?\n/).filter(l => l.trim().length > 0)
  if (lines.length < 2) throw new Error('review CSV missing data rows')
  const header = parseCsvLine(lines[0])
  const req = ['leaf', 'field', 'category', 'stratum_n', 'sample_n', 'reviewer_a', 'reviewer_b', 'final_label', 'reason_code']
  if (req.some((k, i) => header[i] !== k)) throw new Error('unexpected CSV header')

  const seenLeaf = new Set()
  const byStratum = new Map()
  let totalRows = 0, reviewedN = 0, pendingAdjudication = 0
  const counts = {TP: 0, FP: 0, MIXED: 0, UNCLEAR: 0, OUT_OF_SCOPE: 0}

  for (let i = 1; i < lines.length; i++) {
    const cols = parseCsvLine(lines[i])
    if (cols.length !== req.length) throw new Error(`row ${i + 1} column count mismatch`)
    const [leaf, field, category, strNStr, sampNStr, revA, revB, fin, reason] = cols
    if (!leaf || seenLeaf.has(leaf)) throw new Error(`duplicate or empty leaf at row ${i + 1}`)
    seenLeaf.add(leaf)
    const strN = Number(strNStr), sampN = Number(sampNStr)
    if (!Number.isInteger(strN) || strN <= 0 || !Number.isInteger(sampN) || sampN <= 0) {
      throw new Error(`invalid stratum_n/sample_n at row ${i + 1}`)
    }
    for (const lbl of [revA, revB, fin]) {
      if (!ALLOWED.has(lbl)) throw new Error(`invalid label enum '${lbl}' at row ${i + 1}`)
    }
    totalRows++
    const sk = `${field}:${category}`
    if (!byStratum.has(sk)) byStratum.set(sk, {stratum_n: strN, sample_n: sampN, tp: 0, fp: 0, mixed: 0, unclear: 0, out_of_scope: 0, judged: 0, pending: 0})
    const st = byStratum.get(sk)

    let effective = fin
    if (!effective) {
      if (revA && revB && revA !== revB) {
        pendingAdjudication++
        st.pending++
        continue
      }
      if (revA && (!revB || revA === revB)) effective = revA
      else if (revB && !revA) effective = revB
    }
    if (!effective) continue
    reviewedN++
    counts[effective]++
    if (effective === 'TP') { st.tp++; st.judged++ }
    else if (effective === 'FP') { st.fp++; st.judged++ }
    else if (effective === 'MIXED') st.mixed++
    else if (effective === 'UNCLEAR') st.unclear++
    else if (effective === 'OUT_OF_SCOPE') st.out_of_scope++
  }

  // Stratified (N_h / n_h) weighted precision over adjudicated TP / (TP + FP) only.
  // Recall is NEVER computed from hit-only samples.
  let weightedTp = 0
  let weightedDenom = 0
  let completeForWeighted = true
  for (const st of byStratum.values()) {
    if (st.judged === 0) { completeForWeighted = false; continue }
    const w = st.stratum_n / st.judged
    weightedTp += st.tp * w
    weightedDenom += (st.tp + st.fp) * w
  }
  const stratifiedPrecision = (reviewedN > 0 && weightedDenom > 0 && completeForWeighted)
    ? Number((weightedTp / weightedDenom).toFixed(4))
    : null

  return {
    total_rows: totalRows,
    reviewed_n: reviewedN,
    unreviewed_n: totalRows - reviewedN - pendingAdjudication,
    pending_adjudication: pendingAdjudication,
    counts,
    stratified_weighted_precision: stratifiedPrecision,
    recall: null,
    recall_note: 'Hit-only stratified sample cannot compute recall; requires separate unchanged-field + injected controls.',
    strata_count: byStratum.size,
  }
}

if (import.meta.url === `file:///${process.argv[1].replace(/\\/g, '/')}`) {
  const csvPath = process.argv[2]
  if (!csvPath) {
    console.error('usage: node scripts/openhands_metrics.mjs <review-sheet.csv>')
    process.exit(2)
  }
  const text = readFileSync(csvPath, 'utf8')
  console.log(JSON.stringify(evaluateReviewCsv(text), null, 2))
}

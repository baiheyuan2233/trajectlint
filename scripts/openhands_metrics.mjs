import {existsSync, readFileSync} from 'node:fs'
import {dirname, resolve} from 'node:path'
import {fileURLToPath} from 'node:url'

// Imports a local OpenHands stratified review CSV:
//   leaf,field,category,stratum_n,sample_n,reviewer_a,reviewer_b,final_label,reason_code
// Formal mode enforces exact manifest/catalog verification against `docs/openhands-review-manifest.json`
// (window, revision, digest, exact leaf/field/category/stratum_n/sample_n tuples, no dropped strata,
// no duplicates, no forged weights, no cross-window imports).
// Confirmation rule: ONLY dual-reviewer exact agreement OR explicit adjudicated `final_label`
// counts toward `confirmed_n`. Single-reviewer, unreviewed, and disagreement rows are reported separately.
// Formal `stratified_weighted_precision` is `null` unless ALL strata are 100% confirmed.
// `recall` is ALWAYS `null` for hit-only stratified samples.

const __dirname = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(__dirname, '..')
const ALLOWED = new Set(['', 'TP', 'FP', 'MIXED', 'UNCLEAR', 'OUT_OF_SCOPE'])
const REQ_HEADER = ['leaf', 'field', 'category', 'stratum_n', 'sample_n', 'reviewer_a', 'reviewer_b', 'final_label', 'reason_code']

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

function rowSig(leaf, field, category, strN, sampN) {
  return `${leaf}|${field}|${category}|${strN}|${sampN}`
}

function loadManifestCatalog(manifestObj, windowKey) {
  const win = manifestObj.windows?.[windowKey]
  if (!win) throw new Error(`unknown window '${windowKey}' in manifest`)
  const labelsPath = resolve(REPO_ROOT, win.labels_file)
  if (!existsSync(labelsPath)) throw new Error(`missing labels file: ${win.labels_file}`)
  const labels = JSON.parse(readFileSync(labelsPath, 'utf8'))
  if (labels.revision !== win.revision && labels.revision !== manifestObj.revision) {
    throw new Error(`labels revision mismatch for window ${windowKey}`)
  }
  if (labels.digest !== win.canonical_sha256) {
    throw new Error(`labels digest mismatch for window ${windowKey}`)
  }
  const sigs = new Set()
  for (const s of labels.sample ?? []) {
    sigs.add(rowSig(String(s.leaf), s.field, s.category, String(s.stratum_n), String(s.sample_n)))
  }
  return {
    window: windowKey,
    revision: manifestObj.revision,
    digest: win.canonical_sha256,
    sampleRows: sigs.size,
    expectedSigs: sigs,
  }
}

function loadDefaultCatalogs() {
  const mp = resolve(REPO_ROOT, 'docs/openhands-review-manifest.json')
  if (!existsSync(mp)) return null
  const manifest = JSON.parse(readFileSync(mp, 'utf8'))
  const out = {}
  for (const wk of Object.keys(manifest.windows ?? {})) {
    out[wk] = loadManifestCatalog(manifest, wk)
  }
  return out
}

function matchCatalog(parsedRows, expectedDigest, meta) {
  if (meta.allowSyntheticCatalog === true) {
    if (Array.isArray(meta.expectedSample)) {
      const sigs = new Set(meta.expectedSample.map(s => rowSig(String(s.leaf), s.field, s.category, String(s.stratum_n), String(s.sample_n))))
      return {window: meta.window ?? 'synthetic', revision: meta.revision ?? 'synthetic', digest: meta.digest ?? null, sampleRows: sigs.size, expectedSigs: sigs, synthetic: true}
    }
    return {window: meta.window ?? 'synthetic', revision: meta.revision ?? 'synthetic', digest: meta.digest ?? null, sampleRows: parsedRows.length, expectedSigs: null, synthetic: true}
  }
  const manifest = meta.manifest ?? null
  let catalogs
  if (manifest) {
    catalogs = {}
    for (const wk of Object.keys(manifest.windows ?? {})) {
      catalogs[wk] = loadManifestCatalog(manifest, wk)
    }
  } else {
    catalogs = loadDefaultCatalogs()
  }
  if (!catalogs) throw new Error('formal mode requires docs/openhands-review-manifest.json')

  const csvSigs = new Set(parsedRows.map(r => rowSig(r.leaf, r.field, r.category, String(r.strN), String(r.sampN))))
  let chosen = null
  if (meta.window) {
    chosen = catalogs[meta.window]
    if (!chosen) throw new Error(`unknown window '${meta.window}'`)
  } else {
    for (const cat of Object.values(catalogs)) {
      if (cat.sampleRows === csvSigs.size && [...cat.expectedSigs].every(s => csvSigs.has(s))) {
        chosen = cat
        break
      }
    }
  }
  if (!chosen) {
    throw new Error('review CSV does not match any frozen window catalog (missing rows, fake leaf, wrong weights, or cross-window mix)')
  }
  if (meta.revision && meta.revision !== chosen.revision) throw new Error('revision mismatch')
  if (meta.digest && meta.digest !== chosen.digest) throw new Error('digest mismatch')
  if (expectedDigest && /^[0-9a-f]{64}$/i.test(expectedDigest) && expectedDigest.toLowerCase() !== chosen.digest.toLowerCase()) {
    throw new Error('expected digest mismatch')
  }
  if (csvSigs.size !== chosen.sampleRows) {
    throw new Error(`row count mismatch: expected ${chosen.sampleRows}, got ${csvSigs.size}`)
  }
  for (const s of csvSigs) {
    if (!chosen.expectedSigs.has(s)) {
      throw new Error(`row signature not in frozen catalog for window ${chosen.window}: ${s}`)
    }
  }
  for (const s of chosen.expectedSigs) {
    if (!csvSigs.has(s)) {
      throw new Error(`missing required sample row from frozen catalog for window ${chosen.window}: ${s}`)
    }
  }
  return {...chosen, synthetic: false}
}

export function evaluateReviewCsv(csvText, expectedDigest = null, meta = {}) {
  const lines = csvText.replace(/^\uFEFF/, '').split(/\r?\n/).filter(l => l.trim().length > 0)
  if (lines.length < 2) throw new Error('review CSV missing data rows')
  const header = parseCsvLine(lines[0])
  if (header.length !== REQ_HEADER.length || REQ_HEADER.some((k, i) => header[i] !== k)) {
    throw new Error('unexpected CSV header')
  }

  const seenLeaf = new Set()
  const parsedRows = []
  for (let i = 1; i < lines.length; i++) {
    const cols = parseCsvLine(lines[i])
    if (cols.length !== REQ_HEADER.length) throw new Error(`row ${i + 1} column count mismatch`)
    const [leaf, field, category, strNStr, sampNStr, revA, revB, fin, reason] = cols
    if (!leaf || !/^\d+$/.test(leaf) || seenLeaf.has(leaf)) {
      throw new Error(`duplicate, empty, or non-integer leaf at row ${i + 1}`)
    }
    seenLeaf.add(leaf)
    const strN = Number(strNStr), sampN = Number(sampNStr)
    if (!Number.isInteger(strN) || strN <= 0 || !Number.isInteger(sampN) || sampN <= 0 || sampN > strN) {
      throw new Error(`invalid stratum_n/sample_n at row ${i + 1}`)
    }
    for (const lbl of [revA, revB, fin]) {
      if (!ALLOWED.has(lbl)) throw new Error(`invalid label enum '${lbl}' at row ${i + 1}`)
    }
    parsedRows.push({leaf, field, category, strN, sampN, revA, revB, fin, reason})
  }

  const catalog = matchCatalog(parsedRows, expectedDigest, meta)

  const byStratum = new Map()
  let confirmedN = 0, dualAgreedN = 0, adjudicatedN = 0, singleReviewerN = 0
  let unreviewedN = 0, pendingAdjudication = 0
  const counts = {TP: 0, FP: 0, MIXED: 0, UNCLEAR: 0, OUT_OF_SCOPE: 0}

  for (const r of parsedRows) {
    const sk = `${r.field}:${r.category}`
    if (!byStratum.has(sk)) {
      byStratum.set(sk, {stratum_n: r.strN, sample_n: r.sampN, rows_seen: 0, confirmed: 0, tp: 0, fp: 0, mixed: 0, unclear: 0, out_of_scope: 0, judged: 0, pending: 0})
    }
    const st = byStratum.get(sk)
    if (st.stratum_n !== r.strN || st.sample_n !== r.sampN) {
      throw new Error(`inconsistent stratum_n/sample_n within stratum ${sk}`)
    }
    st.rows_seen++

    let effective = ''
    if (r.fin) {
      effective = r.fin
      adjudicatedN++
    } else if (r.revA && r.revB) {
      if (r.revA === r.revB) {
        effective = r.revA
        dualAgreedN++
      } else {
        pendingAdjudication++
        st.pending++
        continue
      }
    } else if (r.revA || r.revB) {
      singleReviewerN++
      continue
    } else {
      unreviewedN++
      continue
    }

    confirmedN++
    st.confirmed++
    counts[effective]++
    if (effective === 'TP') { st.tp++; st.judged++ }
    else if (effective === 'FP') { st.fp++; st.judged++ }
    else if (effective === 'MIXED') st.mixed++
    else if (effective === 'UNCLEAR') st.unclear++
    else if (effective === 'OUT_OF_SCOPE') st.out_of_scope++
  }

  for (const [sk, st] of byStratum.entries()) {
    if (st.rows_seen !== st.sample_n) {
      throw new Error(`stratum ${sk} row count ${st.rows_seen} != declared sample_n ${st.sample_n}`)
    }
  }

  // Formal stratified (N_h / n_h) weighted precision requires 100% confirmed across ALL strata.
  let weightedTp = 0
  let weightedDenom = 0
  let coveredStrata = 0
  let allStrataComplete = true
  for (const st of byStratum.values()) {
    if (st.confirmed < st.sample_n) allStrataComplete = false
    if (st.judged > 0) {
      coveredStrata++
      const w = st.stratum_n / st.judged
      weightedTp += st.tp * w
      weightedDenom += (st.tp + st.fp) * w
    }
  }
  const formalComplete = allStrataComplete && unreviewedN === 0 && singleReviewerN === 0 && pendingAdjudication === 0 && weightedDenom > 0
  const formalPrecision = formalComplete ? Number((weightedTp / weightedDenom).toFixed(4)) : null
  const exploratoryValue = (!formalComplete && confirmedN > 0 && weightedDenom > 0) ? Number((weightedTp / weightedDenom).toFixed(4)) : null

  return {
    window: catalog.window,
    revision: catalog.revision,
    digest: catalog.digest,
    is_synthetic_catalog: catalog.synthetic,
    total_rows: parsedRows.length,
    reviewed_n: confirmedN,
    confirmed_n: confirmedN,
    dual_agreed_n: dualAgreedN,
    adjudicated_n: adjudicatedN,
    single_reviewer_n: singleReviewerN,
    unreviewed_n: unreviewedN,
    pending_adjudication: pendingAdjudication,
    counts,
    stratified_weighted_precision: formalPrecision,
    exploratory_partial_precision: exploratoryValue === null ? null : {
      is_formal: false,
      covered_strata: coveredStrata,
      total_strata: byStratum.size,
      confirmed_n: confirmedN,
      total_rows: parsedRows.length,
      value: exploratoryValue,
    },
    recall: null,
    recall_note: 'Hit-only stratified sample cannot compute recall; requires separate unchanged-field negative sample + injected controls.',
    strata_count: byStratum.size,
  }
}

const NEG_ALLOWED = new Set(['', 'CLEAN', 'FN_LEAK', 'MIXED', 'UNCLEAR', 'OUT_OF_SCOPE'])
const NEG_REQ_HEADER_V1 = ['window', 'leaf', 'field', 'length_bucket', 'stratum_n', 'sample_n', 'inclusion_prob', 'reviewer_a', 'reviewer_b', 'final_label', 'reason_code']
const NEG_REQ_HEADER_V2 = ['window', 'leaf', 'field', 'length_bucket', 'stratum_n', 'sample_n', 'inclusion_prob_num', 'inclusion_prob_den', 'inclusion_prob', 'reviewer_a', 'reviewer_b', 'final_label', 'reason_code']

export function evaluateNegativeSampleCsv(csvText, meta = {}) {
  const lines = csvText.replace(/^\uFEFF/, '').split(/\r?\n/).filter(l => l.trim().length > 0)
  if (lines.length < 2) throw new Error('negative sample CSV missing data rows')
  const header = parseCsvLine(lines[0])
  const isV2 = header.length === NEG_REQ_HEADER_V2.length && NEG_REQ_HEADER_V2.every((k, i) => header[i] === k)
  const isV1 = header.length === NEG_REQ_HEADER_V1.length && NEG_REQ_HEADER_V1.every((k, i) => header[i] === k)
  if (!isV1 && !isV2) {
    throw new Error('unexpected negative sample CSV header (neither frozen v1 nor v2)')
  }
  const version = isV2 ? 'v2' : 'v1'

  let expectedSigs = null
  let manifestRevision = meta.revision ?? 'synthetic'
  let expectedCount = null
  let manifestStrataCount = null
  if (meta.allowSyntheticCatalog === true) {
    if (Array.isArray(meta.expectedSample)) {
      expectedSigs = new Set(meta.expectedSample.map(s => isV2
        ? `${s.window}|${s.leaf}|${s.field}|${s.length_bucket}|${s.stratum_n}|${s.sample_n}|${s.inclusion_prob_num}|${s.inclusion_prob_den}|${s.inclusion_prob}`
        : `${s.window}|${s.leaf}|${s.field}|${s.length_bucket}|${s.stratum_n}|${s.sample_n}|${s.inclusion_prob}`))
      expectedCount = expectedSigs.size
    }
  } else {
    const defaultMp = isV2 ? 'docs/openhands-negative-manifest-v2.json' : 'docs/openhands-negative-manifest.json'
    const defaultCsv = isV2 ? 'docs/openhands-negative-sample-v2-120.csv' : 'docs/openhands-negative-sample-120.csv'
    const negMp = meta.negativeManifestPath ? resolve(meta.negativeManifestPath) : resolve(REPO_ROOT, defaultMp)
    const negCsvPath = meta.negativeCsvPath ? resolve(meta.negativeCsvPath) : resolve(REPO_ROOT, defaultCsv)
    if (!existsSync(negMp)) throw new Error(`formal negative-sample mode requires ${defaultMp}`)
    const negManifest = meta.negativeManifest ?? JSON.parse(readFileSync(negMp, 'utf8'))
    manifestRevision = negManifest.revision
    expectedCount = negManifest.total_negative_sample_items
    if (isV2) {
      manifestStrataCount = Object.values(negManifest.windows ?? {}).reduce((acc, w) => acc + (w.strata?.length ?? 0), 0)
    }
    if (existsSync(negCsvPath)) {
      const refLines = readFileSync(negCsvPath, 'utf8').replace(/^\uFEFF/, '').split(/\r?\n/).filter(l => l.trim().length > 0)
      expectedSigs = new Set()
      const sigCols = isV2 ? 9 : 7
      for (let i = 1; i < refLines.length; i++) {
        const c = parseCsvLine(refLines[i])
        expectedSigs.add(c.slice(0, sigCols).join('|'))
      }
    }
  }

  const seenKey = new Set()
  const byStratum = new Map()
  let confirmedN = 0, dualAgreedN = 0, adjudicatedN = 0, singleReviewerN = 0, unreviewedN = 0, pendingAdjudication = 0
  const counts = {CLEAN: 0, FN_LEAK: 0, MIXED: 0, UNCLEAR: 0, OUT_OF_SCOPE: 0}
  const reqLen = isV2 ? NEG_REQ_HEADER_V2.length : NEG_REQ_HEADER_V1.length
  const sigCols = isV2 ? 9 : 7

  for (let i = 1; i < lines.length; i++) {
    const cols = parseCsvLine(lines[i])
    if (cols.length !== reqLen) throw new Error(`negative row ${i + 1} column count mismatch`)
    const win = cols[0], leaf = cols[1], field = cols[2], bucket = cols[3]
    const strNStr = cols[4], sampNStr = cols[5]
    const probNumStr = isV2 ? cols[6] : sampNStr
    const probDenStr = isV2 ? cols[7] : strNStr
    const probStr = isV2 ? cols[8] : cols[6]
    const revA = isV2 ? cols[9] : cols[7]
    const revB = isV2 ? cols[10] : cols[8]
    const fin = isV2 ? cols[11] : cols[9]

    if (win !== '0..31' && win !== '32..63') throw new Error(`invalid window '${win}' at row ${i + 1}`)
    if (!leaf || !/^\d+$/.test(leaf)) throw new Error(`invalid leaf at row ${i + 1}`)
    const wLeaf = `${win}:${leaf}`
    if (seenKey.has(wLeaf)) throw new Error(`duplicate (window, leaf) '${wLeaf}' at row ${i + 1}`)
    seenKey.add(wLeaf)
    const strN = Number(strNStr), sampN = Number(sampNStr), prob = Number(probStr)
    const pNum = Number(probNumStr), pDen = Number(probDenStr)
    if (!Number.isInteger(strN) || strN <= 0 || !Number.isInteger(sampN) || sampN <= 0 || sampN > strN) {
      throw new Error(`invalid stratum_n/sample_n at row ${i + 1}`)
    }
    if (pNum !== sampN || pDen !== strN) {
      throw new Error(`inclusion_prob rational mismatch at row ${i + 1}`)
    }
    if (!Number.isFinite(prob) || Math.abs(prob - Number((sampN / strN).toFixed(6))) > 1e-6) {
      throw new Error(`inclusion_prob mismatch at row ${i + 1}`)
    }
    for (const lbl of [revA, revB, fin]) {
      if (!NEG_ALLOWED.has(lbl)) throw new Error(`invalid negative label enum '${lbl}' at row ${i + 1}`)
    }
    const sig = cols.slice(0, sigCols).join('|')
    if (expectedSigs && !expectedSigs.has(sig)) {
      throw new Error(`negative row signature not in frozen catalog: ${sig}`)
    }
    const sk = `${win}|${field}|${bucket}`
    if (!byStratum.has(sk)) {
      byStratum.set(sk, {stratum_n: strN, sample_n: sampN, rows_seen: 0, confirmed: 0, fn_leak: 0, clean: 0})
    }
    const st = byStratum.get(sk)
    if (st.stratum_n !== strN || st.sample_n !== sampN) throw new Error(`inconsistent stratum counts in ${sk}`)
    st.rows_seen++

    let effective = ''
    if (fin) { effective = fin; adjudicatedN++ }
    else if (revA && revB) {
      if (revA === revB) { effective = revA; dualAgreedN++ }
      else { pendingAdjudication++; continue }
    } else if (revA || revB) { singleReviewerN++; continue }
    else { unreviewedN++; continue }

    confirmedN++
    st.confirmed++
    counts[effective]++
    if (effective === 'FN_LEAK') st.fn_leak++
    else if (effective === 'CLEAN') st.clean++
  }

  if (expectedCount !== null && seenKey.size !== expectedCount) {
    throw new Error(`negative row count mismatch: expected ${expectedCount}, got ${seenKey.size}`)
  }
  if (expectedSigs && seenKey.size !== expectedSigs.size) {
    throw new Error(`negative catalog size mismatch: expected ${expectedSigs.size}, got ${seenKey.size}`)
  }
  if (isV2 && manifestStrataCount !== null && byStratum.size !== manifestStrataCount) {
    throw new Error(`v2 missing strata: expected ${manifestStrataCount}, got ${byStratum.size}`)
  }
  for (const [sk, st] of byStratum.entries()) {
    if (st.rows_seen !== st.sample_n) {
      throw new Error(`negative stratum ${sk} row count ${st.rows_seen} != declared sample_n ${st.sample_n}`)
    }
  }

  // Stratified Horvitz-Thompson FN-rate estimate & finite-population variance/95% CI
  let totalN = 0, estFnTotal = 0, totalVar = 0, allComplete = true
  for (const st of byStratum.values()) {
    if (st.confirmed < st.sample_n) allComplete = false
    const judged = st.clean + st.fn_leak
    if (judged > 0) {
      const Nh = st.stratum_n
      const nh = judged
      const ph = st.fn_leak / nh
      totalN += Nh
      estFnTotal += Nh * ph
      if (nh > 1 && Nh > nh) {
        totalVar += (Nh * Nh) * (1 - nh / Nh) * (ph * (1 - ph) / (nh - 1))
      }
    }
  }
  const formalComplete = allComplete && unreviewedN === 0 && singleReviewerN === 0 && pendingAdjudication === 0 && totalN > 0
  const formalFnRate = formalComplete ? Number((estFnTotal / totalN).toFixed(6)) : null
  const fnSe = formalComplete ? Number((Math.sqrt(totalVar) / totalN).toFixed(6)) : null
  const fnCi95 = formalComplete ? [
    Number(Math.max(0, formalFnRate - 1.96 * fnSe).toFixed(6)),
    Number(Math.min(1, formalFnRate + 1.96 * fnSe).toFixed(6)),
  ] : null

  return {
    kind: isV2 ? 'unchanged_field_negative_sample_v2' : 'unchanged_field_negative_sample',
    version,
    revision: manifestRevision,
    is_synthetic_catalog: meta.allowSyntheticCatalog === true,
    total_rows: seenKey.size,
    confirmed_n: confirmedN,
    dual_agreed_n: dualAgreedN,
    adjudicated_n: adjudicatedN,
    single_reviewer_n: singleReviewerN,
    unreviewed_n: unreviewedN,
    pending_adjudication: pendingAdjudication,
    counts,
    formal_fn_rate: formalFnRate,
    formal_fn_se: fnSe,
    formal_fn_ci95: fnCi95,
    recall: null,
    recall_note: 'Separate negative-sample review; never merged into hit-only precision denominator or across v1/v2.',
    strata_count: byStratum.size,
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2)
  let windowKey = null
  let negativeMode = false
  let csvPath = null
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--window') windowKey = args[++i]
    else if (args[i] === '--negative') negativeMode = true
    else if (!csvPath) csvPath = args[i]
  }
  if (!csvPath) {
    console.error('usage: node scripts/openhands_metrics.mjs [--negative | --window 0..31|32..63] <review-sheet.csv>')
    process.exit(2)
  }
  const text = readFileSync(csvPath, 'utf8')
  const out = negativeMode
    ? evaluateNegativeSampleCsv(text)
    : evaluateReviewCsv(text, null, windowKey ? {window: windowKey} : {})
  console.log(JSON.stringify(out, null, 2))
}

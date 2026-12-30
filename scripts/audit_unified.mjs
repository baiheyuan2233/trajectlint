import {existsSync, readFileSync} from 'node:fs'
import {dirname, resolve} from 'node:path'
import {fileURLToPath, pathToFileURL} from 'node:url'

// Unified read-only CLI supporting all 3 trajectory formats (`trajectlint`, `moon_trace`, `openhands`),
// optional explicit `--sidecar <file>`, stdin `-`, structured JSON output, and clear exit codes:
//   0 = GO (and publishable when source trace privacy/coverage applies),
//   1 = HOLD / INCOMPLETE / UNAUDITABLE,
//   2 = invalid args, missing bridge, unsupported format/flag combo, or parse error.

const __dirname = dirname(fileURLToPath(import.meta.url))

const IS_STANDALONE_BUNDLE = existsSync(resolve(__dirname, 'manifest.json'))

async function loadSharedValidator() {
  const rel = IS_STANDALONE_BUNDLE ? './trajectlint_validate.mjs' : '../trajectlint_validate.mjs'
  const p = resolve(__dirname, rel)
  if (!existsSync(p)) throw new Error('shared validator module missing')
  return import(pathToFileURL(p).href)
}

function loadBridgeCandidates(bundleRel, repoRels) {
  if (IS_STANDALONE_BUNDLE) {
    const bp = resolve(__dirname, bundleRel)
    if (!existsSync(bp)) throw new Error('bundled bridge missing')
    return import(pathToFileURL(bp).href)
  }
  for (const rel of repoRels) {
    const p = resolve(__dirname, rel)
    if (existsSync(p)) return import(pathToFileURL(p).href)
  }
  throw new Error('required bridge not found')
}

function parseArgs(args) {
  let format = 'auto'
  let sidecarPath = null
  let fileArg = null
  for (let i = 0; i < args.length; i++) {
    const a = args[i]
    if (a === '--format') {
      if (i + 1 >= args.length) throw new Error('missing --format value')
      format = args[++i]
    } else if (a === '--sidecar') {
      if (i + 1 >= args.length) throw new Error('missing --sidecar value')
      sidecarPath = args[++i]
    } else if (a.startsWith('--')) {
      throw new Error('unknown flag')
    } else if (!fileArg) {
      fileArg = a
    } else {
      throw new Error('unexpected positional argument')
    }
  }
  if (!fileArg) throw new Error('missing input file or -')
  if (!['auto', 'trajectlint', 'moon_trace', 'openhands'].includes(format)) {
    throw new Error('unsupported format')
  }
  if (sidecarPath !== null && format !== 'auto' && format !== 'moon_trace') {
    throw new Error('--sidecar is only supported with moon_trace format')
  }
  return {format, sidecarPath, fileArg}
}

try {
  let {format, sidecarPath, fileArg} = parseArgs(process.argv.slice(2))
  const raw = fileArg === '-'
    ? new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(0))
    : new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(fileArg))
  const firstLine = raw.replace(/^\uFEFF/, '').split(/\r?\n/).find(l => l.trim().length > 0)
  if (!firstLine) throw new Error('empty input')

  if (format === 'auto') {
    const sample = firstLine.trim().startsWith('[') ? JSON.parse(raw)[0] : JSON.parse(firstLine)
    if (Array.isArray(sample?.turns)) format = 'trajectlint'
    else if (typeof sample?.root_span_id === 'string' && sample?.spans) format = 'moon_trace'
    else if (Array.isArray(sample?.trajectory)) format = 'openhands'
    else throw new Error('unable to detect supported format')
  }
  if (sidecarPath !== null && format !== 'moon_trace') {
    throw new Error('--sidecar is only supported with moon_trace format')
  }

  let report, exitCode
  if (format === 'trajectlint') {
    const {audit_publishable, audit_provenance, redact} = await loadBridgeCandidates('bridges/trajectlint.mjs', [
      '../_build/js/release/build/cmd/bridge/bridge.js',
      '../_build/js/debug/build/cmd/bridge/bridge.js',
    ])
    const {createTrajectlintValidator} = await loadSharedValidator()
    const validator = createTrajectlintValidator(redact)
    const cleanInput = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
    validator.validateJsonlText(cleanInput)
    const out = typeof audit_publishable === 'function' ? audit_publishable(cleanInput) : audit_provenance(cleanInput, true)
    if (!out) throw new Error('trajectlint rejected input')
    report = {format, action: 'read_only_audit', ...JSON.parse(out)}
    exitCode = report.verdict === 'GO' ? 0 : 1
  } else if (format === 'moon_trace') {
    const {audit_moon_trace, audit_moon_trace_paired} = await loadBridgeCandidates('bridges/moon_trace.mjs', [
      '../integration/_build/js/release/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js',
      '../integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js',
    ])
    if (sidecarPath !== null) {
      const sc = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(sidecarPath))
      const mtOut = audit_moon_trace(raw)
      if (!mtOut) throw new Error('moon_trace source trace rejected input')
      const pairOut = audit_moon_trace_paired(raw, sc)
      if (!pairOut) throw new Error('paired moon_trace rejected input')
      const mt = JSON.parse(mtOut)
      const pair = JSON.parse(pairOut)
      const sourcePublishable = Boolean(mt.publishable)
      const sidecarPublishable = Boolean(pair.sidecar_publishable)
      const pairingOnlyVerdict = pair.pairing_verdict ?? pair.verdict
      const pairingPass = pairingOnlyVerdict === 'GO'
      const publishable = sourcePublishable && sidecarPublishable && pairingPass
      const overallVerdict = publishable ? 'GO' : 'HOLD'
      report = {
        format: 'moon_trace_paired',
        action: 'read_only_audit',
        verdict: overallVerdict,
        publishable,
        source_structure_verdict: mt.structure_verdict,
        source_privacy_verdict: mt.privacy_verdict,
        source_publishable: sourcePublishable,
        sidecar_structure_verdict: pair.sidecar_structure_verdict ?? 'unknown',
        sidecar_privacy_verdict: pair.sidecar_privacy_verdict ?? 'unknown',
        sidecar_publishable: sidecarPublishable,
        pairing_verdict: pairingOnlyVerdict,
        pairing_only_verdict: pairingOnlyVerdict,
        content_verified: Boolean(pair.content_verified),
        source_trace: {
          structure_verdict: mt.structure_verdict,
          privacy_verdict: mt.privacy_verdict,
          publishable: sourcePublishable,
          coverage: mt.coverage,
          privacy: mt.privacy,
          findings: mt.findings ?? [],
        },
        sidecar: {
          structure_verdict: pair.sidecar_structure_verdict ?? 'unknown',
          privacy_verdict: pair.sidecar_privacy_verdict ?? 'unknown',
          publishable: sidecarPublishable,
        },
        pairing: {
          verdict: pair.verdict,
          pairing_verdict: pair.pairing_verdict ?? pair.verdict,
          verified_citations: pair.verified_citations,
          failed_citations: pair.failed_citations,
          unverifiable_citations: pair.unverifiable_citations,
          total_citations: pair.total_citations,
          content_verified: Boolean(pair.content_verified),
          findings: pair.findings ?? [],
        },
        findings: [...(mt.findings ?? []), ...(pair.findings ?? [])],
      }
      exitCode = publishable ? 0 : 1
    } else {
      const out = audit_moon_trace(raw)
      if (!out) throw new Error('moon_trace rejected input')
      report = {format, action: 'read_only_audit', ...JSON.parse(out)}
      exitCode = report.publishable ? 0 : 1
    }
  } else if (format === 'openhands') {
    const {audit_openhands_jsonl} = await loadBridgeCandidates('bridges/openhands.mjs', [
      '../integration/_build/js/release/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js',
      '../integration/_build/js/debug/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js',
    ])
    const out = audit_openhands_jsonl(raw, 6291456)
    if (!out) throw new Error('openhands rejected input')
    report = {format, action: 'read_only_audit', ...JSON.parse(out)}
    if (report.dup_key_rows > 0) throw new Error('openhands duplicate JSON key rejected')
    exitCode = (report.privacy_verdict === 'GO' && !report.incomplete) ? 0 : 1
  } else {
    throw new Error(`unsupported format: ${format}`)
  }
  console.log(JSON.stringify(report, null, 2))
  process.exitCode = exitCode
} catch {
  console.error(JSON.stringify({error: 'Invalid arguments, missing bridge, unsupported format, or read-only audit rejection'}))
  process.exitCode = 2
}

import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Unified read-only CLI supporting all 3 trajectory formats (`trajectlint`, `moon_trace`, `openhands`),
// optional explicit `--sidecar <file>`, stdin `-`, structured JSON output, and clear exit codes:
//   0 = GO, 1 = HOLD / INCOMPLETE / UNAUDITABLE, 2 = invalid args or parse error.

const args = process.argv.slice(2)
let format = 'auto'
let sidecarPath = null
let fileArg = null

for (let i = 0; i < args.length; i++) {
  if (args[i] === '--format') format = args[++i]
  else if (args[i] === '--sidecar') sidecarPath = args[++i]
  else if (!fileArg) fileArg = args[i]
  else {
    console.error(JSON.stringify({error: 'unexpected argument', usage: 'node scripts/audit_unified.mjs [--format auto|trajectlint|moon_trace|openhands] [--sidecar FILE] FILE|-'}))
    process.exit(2)
  }
}
if (!fileArg) {
  console.error(JSON.stringify({error: 'missing input file or -'}))
  process.exit(2)
}

try {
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

  let report, exitCode
  if (format === 'trajectlint') {
    const {audit_provenance} = await import(pathToFileURL(resolve('_build/js/debug/build/cmd/bridge/bridge.js')))
    const out = audit_provenance(raw, true)
    if (!out) throw new Error('trajectlint rejected input')
    report = {format, action: 'read_only_audit', ...JSON.parse(out)}
    exitCode = report.verdict === 'GO' ? 0 : 1
  } else if (format === 'moon_trace') {
    const {audit_moon_trace, audit_moon_trace_paired} = await import(
      pathToFileURL(resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js')),
    )
    if (sidecarPath) {
      const sc = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(sidecarPath))
      const out = audit_moon_trace_paired(raw, sc)
      if (!out) throw new Error('paired moon_trace rejected input')
      report = {format: 'moon_trace_paired', action: 'read_only_audit', ...JSON.parse(out)}
      exitCode = report.verdict === 'GO' ? 0 : 1
    } else {
      const out = audit_moon_trace(raw)
      if (!out) throw new Error('moon_trace rejected input')
      report = {format, ...JSON.parse(out)}
      exitCode = report.publishable ? 0 : 1
    }
  } else if (format === 'openhands') {
    const {audit_openhands_jsonl} = await import(
      pathToFileURL(resolve('integration/_build/js/debug/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js')),
    )
    const out = audit_openhands_jsonl(raw, 6291456)
    if (!out) throw new Error('openhands rejected input')
    report = {format, action: 'read_only_audit', ...JSON.parse(out)}
    exitCode = (report.privacy_verdict === 'GO' && !report.incomplete) ? 0 : 1
  } else {
    throw new Error(`unsupported format: ${format}`)
  }
  console.log(JSON.stringify(report, null, 2))
  process.exitCode = exitCode
} catch {
  console.error(JSON.stringify({error: 'Invalid arguments, unsupported format, or read-only audit rejection'}))
  process.exitCode = 2
}

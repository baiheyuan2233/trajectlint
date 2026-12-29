import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, readFileSync} from 'node:fs'
import {audit_provenance} from '../_build/js/debug/build/cmd/bridge/bridge.js'
import {audit_moon_trace} from '../integration/_build/js/debug/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js'

// Frozen evaluation pipeline reporting Group A / B / C / D strictly separately.
// - Never hardcodes residual/echo counts (reads actual observed counts from verify_external.mjs).
// - Never fails an entire Group C batch on one mixed/unsupported line: decodes per line,
//   classifies format, retains batch-level duplicate call_id checks across trajectlint lines,
//   and reports runner_ok, audit_verdict, coverage, and external_eval_complete distinctly.
// - Never echoes raw file paths, raw lines, or sentinel values in exceptions/output.
// - Supports `--require-external-coverage` (exits non-zero when external coverage is missing or incomplete).

const MAX_LINE_BYTES = 6 * 1024 * 1024 // 6 MiB

function runNodeCaptured(scriptArgs) {
  const res = spawnSync(process.execPath, scriptArgs, {encoding: 'utf8', maxBuffer: 32 * 1024 * 1024})
  if (res.error) throw new Error('subprocess execution error')
  if (res.status !== 0) {
    throw new Error(`subprocess failed (exit=${res.status})`)
  }
  return res.stdout
}

function parseVerifyExternalStats(stdout) {
  let residualObserved = 0
  let echoObserved = 0
  let suiteRows = 0
  let suitesParsed = 0
  for (const line of stdout.split(/\r?\n/)) {
    const m = line.match(/^\[(PASS|FAIL)\]\s+(\S+)\s+(\{.*\})$/)
    if (!m) continue
    const obj = JSON.parse(m[3])
    if (typeof obj.residualCount === 'number') {
      residualObserved += obj.residualCount
      suitesParsed++
    }
    if (typeof obj.echoCount === 'number') {
      echoObserved += obj.echoCount
    }
    if (typeof obj.total === 'number') {
      suiteRows += obj.total
    }
  }
  const lines = stdout.trim().split(/\r?\n/)
  const tail = JSON.parse(lines[lines.length - 1])
  return {
    ok: tail.ok === true,
    total_checks: tail.total_checks,
    failed_checks: tail.failed_checks,
    suites_with_residual_echo_counts: suitesParsed,
    suite_rows_denominator: suiteRows,
    observed_residual_count: suitesParsed > 0 ? residualObserved : null,
    observed_echo_count: suitesParsed > 0 ? echoObserved : null,
  }
}

function hasDuplicateTopLevelKeys(line) {
  let depth = 0
  let i = 0
  const n = line.length
  const seen = new Set()
  let dups = 0
  while (i < n) {
    const c = line[i]
    if (c === '"') {
      let s = ''
      i++
      while (i < n) {
        if (line[i] === '\\' && i + 1 < n) {
          s += line[i] + line[i + 1]
          i += 2
        } else if (line[i] === '"') {
          i++
          break
        } else {
          s += line[i++]
        }
      }
      let j = i
      while (j < n && (line[j] === ' ' || line[j] === '\t' || line[j] === '\r' || line[j] === '\n')) j++
      if (depth === 1 && j < n && line[j] === ':') {
        if (seen.has(s)) dups++
        else seen.add(s)
      }
      continue
    }
    if (c === '{' || c === '[') depth++
    else if (c === '}' || c === ']') depth--
    i++
  }
  return dups > 0
}

function classifyFormat(obj) {
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) return 'unsupported'
  if (Array.isArray(obj.turns)) return 'trajectlint_provenance'
  if (typeof obj.root_span_id === 'string' && obj.spans && typeof obj.spans === 'object' && !Array.isArray(obj.spans)) {
    return 'moon_trace'
  }
  if (Array.isArray(obj.trajectory)) return 'openhands_feedback'
  return 'unsupported'
}

const requireExternal = process.argv.includes('--require-external-coverage')
const extIdx = process.argv.indexOf('--external-jsonl')

const manifest = JSON.parse(readFileSync('docs/eval-manifest.json', 'utf8'))

// Verify frozen Group A fixture hash (LF-normalized so Windows autocrlf and Unix checkouts match byte-for-byte)
const groupAFixture = manifest.groups.A_real_lib_synthetic_input.fixture
const groupARaw = readFileSync(groupAFixture, 'utf8').replace(/\r\n/g, '\n')
const groupASha = createHash('sha256').update(Buffer.from(groupARaw, 'utf8')).digest('hex')
if (groupASha !== manifest.groups.A_real_lib_synthetic_input.sha256) {
  throw new Error('Group A fixture SHA256 mismatch')
}

// Run Group A + B Moon Trace evaluation
const mtStdout = runNodeCaptured(['scripts/run_moon_trace_eval.mjs'])
const mtLines = mtStdout.trim().split(/\r?\n/)
const mtRes = JSON.parse(mtLines[mtLines.length - 1])

// Run Group B external regression suites & parse ACTUAL residual/echo counts (zero hardcoding!)
const extStdout = runNodeCaptured(['scripts/verify_external.mjs'])
const extStats = parseVerifyExternalStats(extStdout)

// Optional OpenHands offline module loader (Stage 3 wires this bridge cleanly)
let ohBridge = null
const ohBridgePath = 'integration/_build/js/debug/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js'
if (existsSync(ohBridgePath)) {
  const {pathToFileURL} = await import('node:url')
  const {resolve} = await import('node:path')
  ohBridge = await import(pathToFileURL(resolve(ohBridgePath)))
}

// Group C: per-line decoding, classification, batch-level dup checking, zero mutation, zero echo
let groupC = {
  status: manifest.groups.C_public_licensed_real_traces.status,
  count: 0,
  coverage: {
    total_lines: 0,
    blank_lines: 0,
    audited_lines: 0,
    unauditable_lines: 0,
    oversized_lines: 0,
    invalid_utf8: false,
    duplicate_key_lines: 0,
    by_format: {},
    bytes_scanned: 0,
    bytes_skipped: 0,
  },
  audit_verdict: 'NOT_RUN',
  go_written_residual: null,
  written_clean: null,
  blocked_not_written: null,
  disk_write_reason: 'read_only_no_disk_write',
  external_eval_complete: false,
  reason: manifest.groups.C_public_licensed_real_traces.reason,
}

if (extIdx !== -1) {
  const extPath = process.argv[extIdx + 1]
  if (!extPath || !existsSync(extPath)) {
    throw new Error('external input file missing or unreadable')
  }
  const rawBufBefore = readFileSync(extPath)
  const shaBefore = createHash('sha256').update(rawBufBefore).digest('hex')

  let decoded
  let invalidUtf8 = false
  try {
    decoded = new TextDecoder('utf-8', {fatal: true}).decode(rawBufBefore)
  } catch {
    invalidUtf8 = true
    decoded = ''
  }

  const cov = {
    total_lines: 0,
    blank_lines: 0,
    audited_lines: 0,
    unauditable_lines: 0,
    oversized_lines: 0,
    invalid_utf8: invalidUtf8,
    duplicate_key_lines: 0,
    by_format: {},
    bytes_scanned: 0,
    bytes_skipped: 0,
  }
  const lineOutcomes = []
  const tlBatchCallIds = new Map()
  let batchDupCallIds = 0
  let anyHold = false
  let anyIncomplete = false

  if (invalidUtf8) {
    cov.bytes_skipped = rawBufBefore.length
    anyIncomplete = true
  } else {
    const rawLines = decoded.replace(/^\uFEFF/, '').split(/\r?\n/)
    cov.total_lines = rawLines.length
    for (let i = 0; i < rawLines.length; i++) {
      const line = rawLines[i]
      if (line.trim() === '') {
        cov.blank_lines++
        continue
      }
      const lineBytes = Buffer.byteLength(line, 'utf8')
      if (lineBytes > MAX_LINE_BYTES) {
        cov.oversized_lines++
        cov.unauditable_lines++
        cov.bytes_skipped += lineBytes
        anyIncomplete = true
        lineOutcomes.push({line_no: i + 1, format: 'oversized_unreviewed', verdict: 'UNAUDITABLE', reason: 'exceeds_6mib_limit'})
        continue
      }
      let obj
      let dupKey = false
      try {
        dupKey = hasDuplicateTopLevelKeys(line)
        if (dupKey) cov.duplicate_key_lines++
        obj = JSON.parse(line)
      } catch {
        cov.unauditable_lines++
        cov.bytes_skipped += lineBytes
        anyIncomplete = true
        lineOutcomes.push({line_no: i + 1, format: 'malformed_json', verdict: 'UNAUDITABLE', reason: 'json_parse_error'})
        continue
      }
      const fmt = classifyFormat(obj)
      cov.by_format[fmt] = (cov.by_format[fmt] ?? 0) + 1
      if (dupKey) {
        anyHold = true
      }

      if (fmt === 'trajectlint_provenance') {
        // Batch-level duplicate call_id tracking across trajectlint lines
        for (const turn of obj.turns ?? []) {
          for (const tc of turn?.tool_calls ?? []) {
            if (typeof tc?.call_id === 'string') {
              const prev = tlBatchCallIds.get(tc.call_id)
              if (prev !== undefined && prev !== i + 1) {
                batchDupCallIds++
                anyHold = true
              } else {
                tlBatchCallIds.set(tc.call_id, i + 1)
              }
            }
          }
        }
        const out = audit_provenance(line, true)
        if (!out) {
          cov.unauditable_lines++
          cov.bytes_skipped += lineBytes
          anyIncomplete = true
          lineOutcomes.push({line_no: i + 1, format: fmt, verdict: 'UNAUDITABLE', reason: dupKey ? 'duplicate_key_rejected' : 'bridge_rejected_schema'})
        } else {
          const rep = JSON.parse(out)
          cov.audited_lines++
          cov.bytes_scanned += lineBytes
          if (rep.verdict !== 'GO' || dupKey) anyHold = true
          lineOutcomes.push({
            line_no: i + 1,
            format: fmt,
            verdict: dupKey ? 'HOLD' : rep.verdict,
            dup_top_level_key: dupKey,
            p0_count: rep.p0_count,
            p1_count: rep.p1_count,
          })
        }
      } else if (fmt === 'moon_trace') {
        const out = audit_moon_trace(line)
        if (!out) {
          cov.unauditable_lines++
          cov.bytes_skipped += lineBytes
          anyIncomplete = true
          lineOutcomes.push({line_no: i + 1, format: fmt, verdict: 'UNAUDITABLE', reason: 'moon_trace_rejected_schema'})
        } else {
          const rep = JSON.parse(out)
          cov.audited_lines++
          cov.bytes_scanned += lineBytes
          const v = rep.publishable && !dupKey ? 'GO' : 'HOLD'
          if (v !== 'GO') anyHold = true
          lineOutcomes.push({
            line_no: i + 1,
            format: fmt,
            verdict: v,
            structure_verdict: rep.structure_verdict,
            privacy_verdict: rep.privacy_verdict,
            dup_top_level_key: dupKey,
            answer_provenance: rep.answer_provenance.status,
          })
        }
      } else if (fmt === 'openhands_feedback' && ohBridge?.audit_openhands_jsonl) {
        const out = ohBridge.audit_openhands_jsonl(line, MAX_LINE_BYTES)
        if (!out) {
          cov.unauditable_lines++
          cov.bytes_skipped += lineBytes
          anyIncomplete = true
          lineOutcomes.push({line_no: i + 1, format: fmt, verdict: 'UNAUDITABLE', reason: 'openhands_bridge_rejected'})
        } else {
          const rep = JSON.parse(out)
          cov.audited_lines++
          cov.bytes_scanned += rep.utf8_bytes_scanned ?? 0
          cov.bytes_skipped += rep.utf8_bytes_skipped ?? 0
          if ((rep.utf8_bytes_skipped ?? 0) > 0 || rep.incomplete === true) anyIncomplete = true
          const v = rep.privacy_verdict === 'GO' && !rep.incomplete && !dupKey ? 'GO' : 'HOLD'
          if (v !== 'GO') anyHold = true
          lineOutcomes.push({
            line_no: i + 1,
            format: fmt,
            verdict: v,
            privacy_verdict: rep.privacy_verdict,
            incomplete: rep.incomplete === true,
            answer_provenance: rep.answer_provenance,
          })
        }
      } else {
        cov.unauditable_lines++
        cov.bytes_skipped += lineBytes
        anyIncomplete = true
        lineOutcomes.push({line_no: i + 1, format: fmt, verdict: 'UNAUDITABLE', reason: 'unsupported_schema'})
      }
    }
  }

  // Assert zero input mutation
  const shaAfter = createHash('sha256').update(readFileSync(extPath)).digest('hex')
  const inputUnchanged = shaBefore === shaAfter
  if (!inputUnchanged) throw new Error('external input file mutated during read-only audit')

  const externalComplete = cov.audited_lines > 0 && cov.unauditable_lines === 0 && !cov.invalid_utf8 && !anyIncomplete
  groupC = {
    status: externalComplete ? 'evaluated_read_only_complete' : 'evaluated_read_only_partial',
    count: cov.total_lines - cov.blank_lines,
    input_unchanged: inputUnchanged,
    batch_cross_line_dup_call_ids: batchDupCallIds,
    coverage: cov,
    audit_verdict: cov.audited_lines === 0 ? 'UNAUDITABLE' : (anyHold || batchDupCallIds > 0 ? 'HOLD' : 'GO'),
    go_written_residual: null,
    written_clean: null,
    blocked_not_written: null,
    disk_write_reason: 'read_only_no_disk_write',
    external_eval_complete: externalComplete,
    lines: lineOutcomes,
  }
}

const runnerOk = mtRes.ok && extStats.ok
const externalOk = !requireExternal || groupC.external_eval_complete

const report = {
  runner_ok: runnerOk,
  ok: runnerOk && externalOk,
  manifest_version: manifest.manifest_version,
  frozen_at: manifest.frozen_at,
  require_external_coverage: requireExternal,
  groups: {
    A_real_lib_synthetic_input: {
      fixture_sha256_verified: true,
      ...mtRes.group_a_baseline,
    },
    B_deterministic_sentinel_injected: {
      verify_external_checks: `${extStats.total_checks - extStats.failed_checks}/${extStats.total_checks}`,
      suites_with_residual_echo_counts: extStats.suites_with_residual_echo_counts,
      suite_rows_denominator: extStats.suite_rows_denominator,
      observed_residual_count: extStats.observed_residual_count,
      observed_echo_count: extStats.observed_echo_count,
      moon_trace_variants_passed: mtRes.group_b_variants_passed,
      sidecar_controls_passed: mtRes.sidecar_controls_passed,
      paired_controls_passed: mtRes.paired_controls_passed,
    },
    C_public_licensed_real_traces: groupC,
    D_independent_maintainer_adoption: manifest.groups.D_independent_maintainer_adoption,
  },
}

console.log(JSON.stringify(report, null, 2))
if (!report.ok) process.exit(1)

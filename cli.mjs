import {createReadStream, existsSync, readFileSync, writeFileSync} from 'node:fs'
import {dirname, resolve} from 'node:path'
import {fileURLToPath, pathToFileURL} from 'node:url'

const __dirname = dirname(fileURLToPath(import.meta.url))

function resolveBridgeUrl() {
  // Standalone offline bundle layout (sibling manifest.json): load ONLY bundled .mjs bridge,
  // never fall back to repository `_build/` artifacts.
  if (existsSync(resolve(__dirname, 'manifest.json'))) {
    const bundled = resolve(__dirname, 'bridges/trajectlint.mjs')
    if (!existsSync(bundled)) throw new Error('bundled bridge missing')
    return pathToFileURL(bundled).href
  }
  const candidates = [
    resolve(__dirname, '_build/js/release/build/cmd/bridge/bridge.js'),
    resolve(__dirname, '_build/js/debug/build/cmd/bridge/bridge.js'),
  ]
  for (const p of candidates) {
    if (existsSync(p)) return pathToFileURL(p).href
  }
  throw new Error('trajectlint JS bridge not found')
}

let bridge, audit, audit_provenance, redact, stream_abort, stream_begin, stream_feed, stream_finish, stream_begin_base

const MAX_STREAM_LINE_BYTES = 16 * 1024 * 1024
const ALLOWED_ROW_KEYS = new Set(['id', 'trajectory_id', 'overall_status', 'unresolved_items', 'referenced_call_ids', 'turns'])
const ALLOWED_TURN_KEYS = new Set(['turn_index', 'role', 'timestamp', 'content', 'tool_calls', 'citations', 'cited_call_ids'])
const ALLOWED_CALL_KEYS = new Set([
  'call_id', 'tool_name', 'url', 'status', 'started_at', 'finished_at', 'http_status',
  'content', 'error_snippet', 'extracted_full_text', 'reported_bytes', 'extracted_text_bytes',
  'execution_mode', 'delivered_at', 'retry_of', 'parallel_group',
])
const ALLOWED_CIT_KEYS = new Set(['claim_id', 'call_ids', 'role'])
const ARRAY_KEYS = new Set(['turns', 'tool_calls', 'unresolved_items', 'referenced_call_ids', 'citations', 'cited_call_ids'])
const INT_KEYS = new Set(['turn_index', 'http_status', 'reported_bytes', 'extracted_text_bytes'])
const RAW_TEXT_KEYS = new Set(['content', 'error_snippet', 'extracted_full_text', 'url'])

// Bounded memo cache for already-verified clean identifier/enum strings (never caches dirty values).
const cleanIdCache = new Set()
function requireCleanId(value) {
  requireValid(typeof value === 'string')
  if (cleanIdCache.has(value)) return
  requireValid(redact(value) === value)
  if (cleanIdCache.size < 4096) cleanIdCache.add(value)
}

function requireValid(ok) {
  if (!ok) throw new Error('invalid input')
}

function time(ns) {
  requireValid(typeof ns === 'string' && /^\d+$/.test(ns))
  return new Date(Number(BigInt(ns) / 1000000n)).toISOString()
}

// Project OTLP spans independently. Never claim a parent-child call order.
function project(batch) {
  const rows = []
  for (const resource of batch.resourceSpans) {
    for (const scope of resource.scopeSpans) {
      for (const span of scope.spans) {
        requireValid(span.traceId && span.spanId)
        const strings = []
        JSON.stringify(span, (_, v) => {
          if (typeof v === 'string') strings.push(v)
          return v
        })
        rows.push({
          id: span.spanId,
          turns: [
            {role: 'event', timestamp: time(span.startTimeUnixNano), content: strings.join('\n')},
            {role: 'event', timestamp: time(span.endTimeUnixNano), content: ''},
          ],
        })
      }
    }
  }
  return rows
}

function readRows(input, otlp) {
  if (otlp) return project(JSON.parse(input))
  return input.split('\n').filter(line => line.trim()).map(line => JSON.parse(line))
}

// Shared strict field allowlist, type, Int32 bound, and identifier-privacy validator.
// Does NOT clone or redact body fields on read-only paths.
function validateFields(obj, allowedSet) {
  requireValid(obj && typeof obj === 'object' && !Array.isArray(obj))
  for (const [key, value] of Object.entries(obj)) {
    requireValid(allowedSet.has(key))
    if (ARRAY_KEYS.has(key)) {
      requireValid(Array.isArray(value))
    } else if (INT_KEYS.has(key)) {
      requireValid(Number.isSafeInteger(value) && value >= 0 && value <= 2147483647)
    } else {
      requireValid(typeof value === 'string')
      if (!RAW_TEXT_KEYS.has(key)) requireCleanId(value)
    }
  }
}

function validateCitations(citations) {
  for (const cit of citations) {
    requireValid(cit && typeof cit === 'object' && !Array.isArray(cit))
    for (const key of Object.keys(cit)) {
      requireValid(ALLOWED_CIT_KEYS.has(key))
    }
    if ('claim_id' in cit) requireCleanId(cit.claim_id)
    requireValid(Array.isArray(cit.call_ids))
    for (const v of cit.call_ids) requireCleanId(v)
    if ('role' in cit) {
      requireValid(typeof cit.role === 'string' && ['supporting', 'negative_evidence'].includes(cit.role.toLowerCase()))
    }
  }
}

function validateRow(row) {
  validateFields(row, ALLOWED_ROW_KEYS)
  requireValid(Array.isArray(row.turns))
  if ('referenced_call_ids' in row) {
    for (const v of row.referenced_call_ids) requireCleanId(v)
  }
  if ('unresolved_items' in row) {
    for (const v of row.unresolved_items) requireValid(typeof v === 'string')
  }
  for (const turn of row.turns) {
    validateFields(turn, ALLOWED_TURN_KEYS)
    if ('citations' in turn) validateCitations(turn.citations)
    if ('cited_call_ids' in turn) {
      for (const v of turn.cited_call_ids) requireCleanId(v)
    }
    if ('tool_calls' in turn) {
      for (const call of turn.tool_calls) {
        validateFields(call, ALLOWED_CALL_KEYS)
        requireValid(!('content' in call && 'extracted_full_text' in call))
      }
    }
  }
}

// Redact a validated deep copy strictly for `--redact` write mode.
function redactRows(rows) {
  const copy = structuredClone(rows)
  for (const row of copy) {
    validateRow(row)
    if (row.unresolved_items) row.unresolved_items = row.unresolved_items.map(v => redact(v))
    for (const turn of row.turns) {
      if (turn.content) turn.content = redact(turn.content)
      for (const call of turn.tool_calls ?? []) {
        const before = call.content ?? call.extracted_full_text ?? ''
        for (const key of ['url', 'content', 'error_snippet', 'extracted_full_text']) {
          if (call[key]) call[key] = redact(call[key])
        }
        const after = call.content ?? call.extracted_full_text ?? ''
        for (const key of ['reported_bytes', 'extracted_text_bytes']) {
          if (before !== after && key in call && call[key] === Buffer.byteLength(before)) {
            call[key] = Buffer.byteLength(after)
          }
        }
      }
    }
  }
  return copy
}

const encode = rows => rows.map(row => JSON.stringify(row)).join('\n') + '\n'

function validateCompleteLines(text, lineState) {
  let start = 0
  while (start < text.length) {
    const nl = text.indexOf('\n', start)
    const end = nl === -1 ? text.length : nl
    lineState.lineNo++
    const line = text.slice(start, end)
    if (Buffer.byteLength(line, 'utf8') > MAX_STREAM_LINE_BYTES) {
      throw new Error(`line ${lineState.lineNo} exceeds 16 MiB streaming limit`)
    }
    const trimmed = line.trim()
    if (trimmed.length > 0) {
      const obj = JSON.parse(trimmed)
      validateRow(obj)
    }
    if (nl === -1) break
    start = nl + 1
  }
}

async function runStream(file, provenance, strict) {
  if (!provenance && !stream_begin_base) {
    throw new Error('JS bridge does not export stream_begin_base required for default --stream mode')
  }
  const handle = provenance ? stream_begin(strict) : stream_begin_base()
  const decoder = new TextDecoder('utf-8', {fatal: true})
  const inputStream = file === '-' ? process.stdin : createReadStream(file)
  const pendingParts = []
  let pendingBytes = 0
  let sawFirstNonEmpty = false
  const lineState = {lineNo: 0}
  try {
    for await (const rawChunk of inputStream) {
      let text = decoder.decode(rawChunk, {stream: true})
      if (text.length === 0) continue
      if (!sawFirstNonEmpty) {
        sawFirstNonEmpty = true
        if (text.startsWith('\uFEFF')) text = text.slice(1)
        if (text.length === 0) continue
      }
      const lastNl = text.lastIndexOf('\n')
      if (lastNl === -1) {
        pendingBytes += Buffer.byteLength(text, 'utf8')
        if (pendingBytes > MAX_STREAM_LINE_BYTES) {
          throw new Error(`line ${lineState.lineNo + 1} exceeds 16 MiB streaming limit`)
        }
        pendingParts.push(text)
        continue
      }
      const headPart = text.slice(0, lastNl + 1)
      const tailPart = text.slice(lastNl + 1)
      const complete = pendingParts.length > 0
        ? (pendingParts.push(headPart), pendingParts.join(''))
        : headPart
      pendingParts.length = 0
      pendingBytes = 0
      // Validate lines strictly (excludes trailing empty slice after final \n)
      validateCompleteLines(complete.slice(0, -1), lineState)
      const err = stream_feed(handle, complete)
      if (err !== '') throw new Error(err)
      if (tailPart.length > 0) {
        pendingBytes = Buffer.byteLength(tailPart, 'utf8')
        if (pendingBytes > MAX_STREAM_LINE_BYTES) {
          throw new Error(`line ${lineState.lineNo + 1} exceeds 16 MiB streaming limit`)
        }
        pendingParts.push(tailPart)
      }
    }
    const finalText = decoder.decode()
    if (finalText.length > 0) {
      let t = finalText
      if (!sawFirstNonEmpty && t.startsWith('\uFEFF')) t = t.slice(1)
      pendingBytes += Buffer.byteLength(t, 'utf8')
      if (pendingBytes > MAX_STREAM_LINE_BYTES) {
        throw new Error(`line ${lineState.lineNo + 1} exceeds 16 MiB streaming limit`)
      }
      pendingParts.push(t)
    }
    if (pendingParts.length > 0) {
      const rem = pendingParts.join('')
      pendingParts.length = 0
      validateCompleteLines(rem, lineState)
      const err = stream_feed(handle, rem)
      if (err !== '') throw new Error(err)
    }
    const out = stream_finish(handle)
    requireValid(out !== '')
    return JSON.parse(out)
  } catch (e) {
    stream_abort(handle)
    throw e
  }
}

async function run(args) {
  let otlp = false
  let provenance = false
  let strict = false
  let stream = false
  while (args.length > 0 && args[0].startsWith('--')) {
    const flag = args.shift()
    if (flag === '--otlp') otlp = true
    else if (flag === '--provenance') provenance = true
    else if (flag === '--provenance-strict') {
      provenance = true
      strict = true
    } else if (flag === '--stream') {
      stream = true
    } else {
      throw new Error('unknown flag')
    }
  }
  const [file, flag, destination] = args
  requireValid(Boolean(file))
  requireValid(args.length === 1 || (args.length === 3 && flag === '--redact' && Boolean(destination) && destination !== '-'))
  // Never silently fall back from `--stream` to full-batch when combined with incompatible flags.
  if (stream) {
    requireValid(!destination && !otlp)
    return runStream(file, provenance, strict)
  }
  const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(file === '-' ? 0 : file))
  const input = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
  const rows = readRows(input, otlp)
  for (const row of rows) validateRow(row)
  const runAudit = jsonl => {
    const out = provenance ? audit_provenance(jsonl, strict) : audit(jsonl)
    requireValid(out !== '')
    return JSON.parse(out)
  }
  const before = runAudit(otlp ? encode(rows) : input)
  if (!destination) return before
  const clean = encode(redactRows(rows))
  const after = runAudit(clean)
  // Retain original non-privacy P0 blockers (including R08-*) AND uncertain-boundary redaction blockers.
  const blockers = before.findings.filter(
    f => f.severity === 'P0' && (!f.rule_id.startsWith('R06-') || f.rule_id === 'R06-UNCERTAIN-BOUNDARY'),
  )
  const verdict = blockers.length ? 'HOLD' : after.verdict
  if (verdict === 'GO') writeFileSync(destination, clean, {flag: 'wx', mode: 0o600})
  return {before, after, blockers, verdict, written: verdict === 'GO'}
}

try {
  bridge = await import(resolveBridgeUrl())
  ;({audit, audit_provenance, redact, stream_abort, stream_begin, stream_feed, stream_finish} = bridge)
  stream_begin_base = typeof bridge.stream_begin_base === 'function' ? bridge.stream_begin_base : null
  const result = await run(process.argv.slice(2))
  console.log(JSON.stringify(result))
  process.exitCode = result.verdict === 'GO' ? 0 : 1
} catch {
  console.error(JSON.stringify({
    error: 'Invalid arguments, missing bridge, input, unsupported fields, or file I/O failure',
    usage: 'node cli.mjs [--otlp] [--stream] [--provenance|--provenance-strict] FILE|- [--redact NEW_FILE]',
  }))
  process.exitCode = 2
}

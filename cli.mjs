import {createReadStream, existsSync, readFileSync, writeFileSync} from 'node:fs'
import {dirname, resolve} from 'node:path'
import {fileURLToPath, pathToFileURL} from 'node:url'
import {createTrajectlintValidator, MAX_STREAM_LINE_BYTES, requireValid} from './trajectlint_validate.mjs'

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

let bridge, audit, audit_provenance, audit_publishable, diagnose_causal, minimize_fault, minimize_fault_repro, compare_policies, redact, stream_abort, stream_begin, stream_begin_publishable, stream_feed, stream_finish, stream_begin_base
let validator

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
  return validator.validateJsonlText(input)
}

// Redact a validated deep copy strictly for `--redact` write mode.
function redactRows(rows) {
  const copy = structuredClone(rows)
  for (const row of copy) {
    validator.validateRow(row)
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

async function runStream(file, provenance, strict) {
  if (!provenance && !stream_begin_base) {
    throw new Error('JS bridge does not export stream_begin_base required for default --stream mode')
  }
  const handle = !provenance
    ? stream_begin_base()
    : (strict && stream_begin_publishable ? stream_begin_publishable() : stream_begin(strict))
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
      validator.validateCompleteLines(complete.slice(0, -1), lineState)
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
      validator.validateCompleteLines(rem, lineState)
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
  let diagnose = false
  let comparePolicies = false
  let minimize = false
  let targetRule = 'R08-FUTURE-EVIDENCE'
  let seed = 1337
  let writeRepro = null
  const seenFlags = new Set()
  const takeValue = flag => {
    const val = args.shift()
    requireValid(val !== undefined && val !== '' && !val.startsWith('--'))
    return val
  }
  while (args.length > 0 && args[0].startsWith('--')) {
    const flag = args.shift()
    requireValid(!seenFlags.has(flag))
    seenFlags.add(flag)
    if (flag === '--otlp') otlp = true
    else if (flag === '--provenance') provenance = true
    else if (flag === '--provenance-strict') {
      provenance = true
      strict = true
    } else if (flag === '--stream') {
      stream = true
    } else if (flag === '--diagnose') {
      diagnose = true
    } else if (flag === '--compare-policies') {
      comparePolicies = true
    } else if (flag === '--minimize') {
      minimize = true
    } else if (flag === '--target-rule') {
      targetRule = takeValue(flag)
    } else if (flag === '--seed') {
      const val = takeValue(flag)
      requireValid(/^-?\d+$/.test(val))
      const big = BigInt(val)
      requireValid(big >= -2147483648n && big <= 2147483647n)
      seed = Number(big)
    } else if (flag === '--write-repro') {
      const val = takeValue(flag)
      requireValid(val !== '-')
      writeRepro = val
    } else {
      throw new Error('unknown flag')
    }
  }
  const [file, flag, destination] = args
  requireValid(Boolean(file))
  requireValid(args.length === 1 || (args.length === 3 && flag === '--redact' && Boolean(destination) && destination !== '-'))

  // Strict mutual-exclusion & sub-flag scoping BEFORE reading input or touching disk
  const primaryModes = [stream, diagnose, comparePolicies, minimize].filter(Boolean).length
  requireValid(primaryModes <= 1)
  if (otlp) {
    requireValid(!stream && !diagnose && !comparePolicies && !minimize)
  }
  if (seenFlags.has('--provenance') && seenFlags.has('--provenance-strict')) {
    throw new Error('conflicting provenance flags')
  }
  if (diagnose || comparePolicies || minimize) {
    requireValid(!provenance && !strict && !destination && !otlp && !stream)
  }
  const hasMinSubflag = seenFlags.has('--target-rule') || seenFlags.has('--seed') || seenFlags.has('--write-repro')
  if (hasMinSubflag) {
    requireValid(minimize)
  }
  if (writeRepro !== null) {
    requireValid(!existsSync(writeRepro))
  }

  if (minimize) {
    requireValid(Boolean(minimize_fault))
    const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(file === '-' ? 0 : file))
    const input = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
    validator.validateJsonlText(input)
    const t0 = performance.now()
    if (writeRepro !== null) {
      requireValid(Boolean(minimize_fault_repro))
      const out = minimize_fault_repro(input, targetRule, seed)
      requireValid(out !== '')
      const env = JSON.parse(out)
      const runtime_ms = Math.round(performance.now() - t0)
      if (!env.safe_to_write || !env.redacted_jsonl) {
        return {...env.report, runtime_ms, written: false, safe_to_write: false, reason: env.reason, verdict: 'HOLD'}
      }
      writeFileSync(writeRepro, env.redacted_jsonl, {flag: 'wx', mode: 0o600})
      return {...env.report, runtime_ms, written: true, safe_to_write: true, reason: env.reason, verdict: 'HOLD'}
    }
    const out = minimize_fault(input, targetRule, seed)
    requireValid(out !== '')
    const rep = JSON.parse(out)
    const runtime_ms = Math.round(performance.now() - t0)
    return {...rep, runtime_ms, written: false, verdict: rep.target_preserved ? 'HOLD' : 'ERR'}
  }
  if (comparePolicies) {
    requireValid(Boolean(compare_policies))
    const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(file === '-' ? 0 : file))
    const input = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
    validator.validateJsonlText(input)
    const out = compare_policies(input)
    requireValid(out !== '')
    const rep = JSON.parse(out)
    return {...rep, verdict: rep.observed_verdict}
  }
  if (diagnose) {
    requireValid(Boolean(diagnose_causal))
    const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(file === '-' ? 0 : file))
    const input = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
    validator.validateJsonlText(input)
    const out = diagnose_causal(input)
    requireValid(out !== '')
    return JSON.parse(out)
  }
  // Never silently fall back from `--stream` to full-batch when combined with incompatible flags.
  if (stream) {
    requireValid(!destination && !otlp)
    return runStream(file, provenance, strict)
  }
  const raw = new TextDecoder('utf-8', {fatal: true}).decode(readFileSync(file === '-' ? 0 : file))
  const input = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
  const rows = readRows(input, otlp)
  if (otlp) {
    for (const row of rows) validator.validateRow(row)
  }
  const runAudit = jsonl => {
    const out = !provenance
      ? audit(jsonl)
      : (strict && audit_publishable ? audit_publishable(jsonl) : audit_provenance(jsonl, strict))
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
  audit_publishable = typeof bridge.audit_publishable === 'function' ? bridge.audit_publishable : null
  diagnose_causal = typeof bridge.diagnose_causal === 'function' ? bridge.diagnose_causal : null
  minimize_fault = typeof bridge.minimize_fault === 'function' ? bridge.minimize_fault : null
  minimize_fault_repro = typeof bridge.minimize_fault_repro === 'function' ? bridge.minimize_fault_repro : null
  compare_policies = typeof bridge.compare_policies === 'function' ? bridge.compare_policies : null
  stream_begin_publishable = typeof bridge.stream_begin_publishable === 'function' ? bridge.stream_begin_publishable : null
  stream_begin_base = typeof bridge.stream_begin_base === 'function' ? bridge.stream_begin_base : null
  validator = createTrajectlintValidator(redact)
  const result = await run(process.argv.slice(2))
  console.log(JSON.stringify(result))
  process.exitCode = result.verdict === 'GO' ? 0 : 1
} catch {
  console.error(JSON.stringify({
    error: 'Invalid arguments, missing bridge, input, unsupported fields, or file I/O failure',
    usage: 'node cli.mjs [--otlp] [--stream] [--provenance|--provenance-strict] [--diagnose] [--minimize [--target-rule RULE] [--seed N] [--write-repro NEW_FILE]] FILE|- [--redact NEW_FILE]',
  }))
  process.exitCode = 2
}

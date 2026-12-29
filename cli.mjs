import {readFileSync, writeFileSync} from 'node:fs'
import {audit, audit_provenance, redact} from './_build/js/debug/build/cmd/bridge/bridge.js'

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
        rows.push({id: span.spanId, turns: [
          {role:'event', timestamp:time(span.startTimeUnixNano), content:strings.join('\n')},
          {role:'event', timestamp:time(span.endTimeUnixNano), content:''}
        ]})
      }
    }
  }
  return rows
}

function readRows(input, otlp) {
  if (otlp) return project(JSON.parse(input))
  return input.split('\n').filter(line => line.trim()).map(line => JSON.parse(line))
}

// Refuse unknown columns rather than copying unreviewed data to the output.
function fields(obj, allowed) {
  requireValid(obj && typeof obj === 'object' && !Array.isArray(obj))
  for (const [key, value] of Object.entries(obj)) {
    requireValid(allowed.includes(key))
    if (['turns','tool_calls','unresolved_items','referenced_call_ids','citations','cited_call_ids'].includes(key)) {
      requireValid(Array.isArray(value))
    } else if (['turn_index','http_status','reported_bytes','extracted_text_bytes'].includes(key)) {
      requireValid(Number.isSafeInteger(value) && value >= 0 && value <= 2147483647)
    } else {
      requireValid(typeof value === 'string')
      if (!['content','error_snippet','extracted_full_text','url'].includes(key))
        requireValid(redact(value) === value)
    }
  }
}

function validateCitations(citations) {
  for (const cit of citations) {
    requireValid(cit && typeof cit === 'object' && !Array.isArray(cit))
    for (const key of Object.keys(cit)) {
      requireValid(['claim_id','call_ids','role'].includes(key))
    }
    if ('claim_id' in cit) {
      requireValid(typeof cit.claim_id === 'string' && redact(cit.claim_id) === cit.claim_id)
    }
    requireValid(Array.isArray(cit.call_ids))
    requireValid(cit.call_ids.every(v => typeof v === 'string' && redact(v) === v))
    if ('role' in cit) {
      requireValid(typeof cit.role === 'string' && ['supporting','negative_evidence'].includes(cit.role.toLowerCase()))
    }
  }
}

function cleanRows(rows) {
  const copy = structuredClone(rows)
  for (const row of copy) {
    fields(row,['id','trajectory_id','overall_status','unresolved_items','referenced_call_ids','turns'])
    requireValid((row.referenced_call_ids ?? []).every(v => typeof v === 'string' && redact(v) === v))
    if (row.unresolved_items) row.unresolved_items = row.unresolved_items.map(v => {
      requireValid(typeof v === 'string')
      return redact(v)
    })
    for (const turn of row.turns) {
      fields(turn,['turn_index','role','timestamp','content','tool_calls','citations','cited_call_ids'])
      if (turn.citations) validateCitations(turn.citations)
      if (turn.cited_call_ids) requireValid(turn.cited_call_ids.every(v => typeof v === 'string' && redact(v) === v))
      if (turn.content) turn.content = redact(turn.content)
      for (const call of turn.tool_calls ?? []) {
        fields(call,['call_id','tool_name','url','status','started_at','finished_at','http_status',
          'content','error_snippet','extracted_full_text','reported_bytes','extracted_text_bytes',
          'execution_mode','delivered_at','retry_of','parallel_group'])
        requireValid(!('content' in call && 'extracted_full_text' in call))
        const before = call.content ?? call.extracted_full_text ?? ''
        for (const key of ['url','content','error_snippet','extracted_full_text'])
          if (call[key]) call[key] = redact(call[key])
        const after = call.content ?? call.extracted_full_text ?? ''
        for (const key of ['reported_bytes','extracted_text_bytes'])
          if (before !== after && key in call && call[key] === Buffer.byteLength(before))
            call[key] = Buffer.byteLength(after)
      }
    }
  }
  return copy
}

const encode = rows => rows.map(row => JSON.stringify(row)).join('\n') + '\n'
function run(args) {
  let otlp = false
  let provenance = false
  let strict = false
  while (args.length > 0 && args[0].startsWith('--')) {
    const flag = args.shift()
    if (flag === '--otlp') otlp = true
    else if (flag === '--provenance') provenance = true
    else if (flag === '--provenance-strict') {
      provenance = true
      strict = true
    } else {
      throw new Error('unknown flag')
    }
  }
  const [file, flag, destination] = args
  requireValid(args.length === 1 || (args.length === 3 && flag === '--redact' && destination !== '-'))
  const raw = new TextDecoder('utf-8',{fatal:true}).decode(readFileSync(file === '-' ? 0 : file))
  const input = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
  const rows = readRows(input, otlp)
  const runAudit = jsonl => {
    const out = provenance ? audit_provenance(jsonl, strict) : audit(jsonl)
    requireValid(out !== '')
    return JSON.parse(out)
  }
  const before = runAudit(encode(rows))
  const clean = encode(cleanRows(rows))
  if (!destination) return before
  const after = runAudit(clean)
  // Retain original non-privacy P0 blockers (including R08-*) AND uncertain-boundary redaction blockers.
  const blockers = before.findings.filter(
    f => f.severity === 'P0' && (!f.rule_id.startsWith('R06-') || f.rule_id === 'R06-UNCERTAIN-BOUNDARY')
  )
  const verdict = blockers.length ? 'HOLD' : after.verdict
  if (verdict === 'GO') writeFileSync(destination, clean, {flag:'wx',mode:0o600})
  return {before, after, blockers, verdict, written:verdict === 'GO'}
}

try {
  const result = run(process.argv.slice(2))
  console.log(JSON.stringify(result))
  process.exitCode = result.verdict === 'GO' ? 0 : 1
} catch {
  console.error(JSON.stringify({error:'Invalid arguments, input, unsupported fields, or file I/O failure',
    usage:'node cli.mjs [--otlp] [--provenance|--provenance-strict] FILE|- [--redact NEW_FILE]'}))
  process.exitCode = 2
}

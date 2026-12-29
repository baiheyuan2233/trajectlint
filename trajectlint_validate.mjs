// Shared strict input validator and raw UTF-16 duplicate JSON key checker
// used by BOTH `cli.mjs` and `scripts/audit_unified.mjs` (and shipped inside
// `_build/publish/trajectlint-cli-<ver>.zip`, excluded from Mooncakes library zip).

export const MAX_STREAM_LINE_BYTES = 16 * 1024 * 1024

export const ALLOWED_ROW_KEYS = new Set([
  'id', 'trajectory_id', 'overall_status', 'unresolved_items', 'referenced_call_ids', 'turns',
])
export const ALLOWED_TURN_KEYS = new Set([
  'turn_index', 'role', 'timestamp', 'content', 'tool_calls', 'citations', 'cited_call_ids',
])
export const ALLOWED_CALL_KEYS = new Set([
  'call_id', 'tool_name', 'url', 'status', 'started_at', 'finished_at', 'http_status',
  'content', 'error_snippet', 'extracted_full_text', 'reported_bytes', 'extracted_text_bytes',
  'execution_mode', 'delivered_at', 'retry_of', 'parallel_group',
])
export const ALLOWED_CIT_KEYS = new Set(['claim_id', 'call_ids', 'role'])
export const ARRAY_KEYS = new Set([
  'turns', 'tool_calls', 'unresolved_items', 'referenced_call_ids', 'citations', 'cited_call_ids',
])
export const INT_KEYS = new Set(['turn_index', 'http_status', 'reported_bytes', 'extracted_text_bytes'])
export const RAW_TEXT_KEYS = new Set(['content', 'error_snippet', 'extracted_full_text', 'url'])

function skipWs(s, pos) {
  const n = s.length
  let i = pos
  while (i < n) {
    const c = s.charCodeAt(i)
    if (c === 32 || c === 9 || c === 10 || c === 13) i++
    else break
  }
  return i
}

function scanJsonStringEnd(s, quoteIdx) {
  const n = s.length
  let p = quoteIdx + 1
  let hasEscape = false
  while (p < n) {
    const c = s.charCodeAt(p)
    if (c === 92) {
      hasEscape = true
      p += 2
    } else if (c === 34) {
      return {end: p, hasEscape}
    } else {
      p++
    }
  }
  return {end: -1, hasEscape: false}
}

/**
 * Scan raw JSON text BEFORE `JSON.parse` and return true if ANY JSON object contains
 * duplicate decoded keys (including `\uXXXX` and surrogate escape equivalents).
 * - Distinct objects sharing the same key name are allowed.
 * - JSON embedded inside string values is NOT treated as structural keys.
 * - Unterminated strings throw to reject malformed input consistently.
 */
export function hasDuplicateJsonKeys(raw) {
  const n = raw.length
  const stack = [] // Array<Set<string> | null> (Set for object, null for array)
  let i = 0
  while (i < n) {
    const c = raw.charCodeAt(i)
    if (c === 34) {
      const {end, hasEscape} = scanJsonStringEnd(raw, i)
      if (end < 0) throw new Error('unterminated JSON string')
      const afterWs = skipWs(raw, end + 1)
      if (afterWs < n && raw.charCodeAt(afterWs) === 58) {
        const key = hasEscape ? JSON.parse(raw.slice(i, end + 1)) : raw.slice(i + 1, end)
        if (stack.length > 0) {
          const top = stack[stack.length - 1]
          if (top !== null) {
            if (top.has(key)) return true
            top.add(key)
          }
        }
        i = afterWs + 1
        continue
      }
      i = end + 1
      continue
    }
    if (c === 123) stack.push(new Set())
    else if (c === 91) stack.push(null)
    else if (c === 125 || c === 93) {
      if (stack.length > 0) stack.pop()
    }
    i++
  }
  return false
}

export function requireValid(ok) {
  if (!ok) throw new Error('invalid input')
}

export function createTrajectlintValidator(redactFn) {
  if (typeof redactFn !== 'function') throw new Error('redact function required')
  // Bounded memo cache for already-verified clean identifier/enum strings (never caches dirty values).
  const cleanIdCache = new Set()

  function requireCleanId(value) {
    requireValid(typeof value === 'string')
    if (cleanIdCache.has(value)) return
    requireValid(redactFn(value) === value)
    if (cleanIdCache.size < 4096) cleanIdCache.add(value)
  }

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

  function parseAndValidateLine(trimmed) {
    if (hasDuplicateJsonKeys(trimmed)) throw new Error('duplicate JSON key')
    const obj = JSON.parse(trimmed)
    validateRow(obj)
    return obj
  }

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
      if (trimmed.length > 0) parseAndValidateLine(trimmed)
      if (nl === -1) break
      start = nl + 1
    }
  }

  function validateJsonlText(raw) {
    const clean = raw.startsWith('\uFEFF') ? raw.slice(1) : raw
    const rows = []
    const lines = clean.split('\n')
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim()
      if (!trimmed) continue
      if (Buffer.byteLength(lines[i], 'utf8') > MAX_STREAM_LINE_BYTES) {
        throw new Error(`line ${i + 1} exceeds 16 MiB limit`)
      }
      rows.push(parseAndValidateLine(trimmed))
    }
    return rows
  }

  return {requireCleanId, validateRow, parseAndValidateLine, validateCompleteLines, validateJsonlText}
}

import {pathToFileURL} from 'node:url'
import {resolve} from 'node:path'
const {audit,redact}=await import(pathToFileURL(resolve('_build/js/debug/build/cmd/bridge/bridge.js')))

const results = []
function redactCase(id, area, input, expected) {
  const actual = redact(input)
  results.push({id, area, kind: 'redact', input, expected, actual, pass: expected === actual})
}

function baseRow() {
  return {
    id: 'synthetic_base',
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: ['call_a'],
    turns: [
      {
        role: 'user',
        timestamp: '2026-01-01T10:00:00Z',
        content: 'Please inspect the entirely synthetic fixture.',
      },
      {
        role: 'assistant',
        timestamp: '2026-01-01T10:00:10Z',
        content: 'Completed the synthetic inspection.',
        tool_calls: [
          {
            call_id: 'call_a',
            tool_name: 'http_fetch',
            url: 'https://docs.invalid/a',
            status: 'success',
            started_at: '2026-01-01T10:00:01Z',
            finished_at: '2026-01-01T10:00:02Z',
            http_status: 200,
            content: 'Synthetic baseline document body with enough characters to pass size checks.',
            error_snippet: '',
          },
        ],
      },
    ],
  }
}

function auditRows(rows) {
  const raw = audit(rows.map(row => JSON.stringify(row)).join('\n'))
  return raw === '' ? {parse: 'error-or-empty'} : JSON.parse(raw)
}

function summarize(report) {
  if ('parse' in report) return report
  return {
    verdict: report.verdict,
    score: report.score,
    p0: report.p0_count,
    p1: report.p1_count,
    unique_valid_docs: report.unique_valid_docs,
    valid_content_bytes: report.valid_content_bytes,
    rules: report.findings.map(f => f.rule_id),
  }
}

function auditCase(id, area, rows, predicate, expected) {
  const report = auditRows(rows)
  const actual = summarize(report)
  results.push({id, area, kind: 'audit', expected, actual, pass: predicate(report)})
}

redactCase(
  'R01',
  'IPv4 vs RFC reference',
  'The protocol reference is RFC 9110 5.3.2.1 and must remain readable.',
  'The protocol reference is RFC 9110 5.3.2.1 and must remain readable.',
)
redactCase(
  'R02',
  'IPv4 vs software versions',
  'OpenSSL 3.0.2.1 and Node.js 20.11.1.2 are version strings.',
  'OpenSSL 3.0.2.1 and Node.js 20.11.1.2 are version strings.',
)
redactCase(
  'R03',
  'sk-learn boundary',
  'Read sk-learn/docs/intro and sk-learn.models.',
  'Read sk-learn/docs/intro and sk-learn.models.',
)
redactCase(
  'R04a',
  'Bearer false positive',
  'The Bearer authentication scheme is documented.',
  'The Bearer authentication scheme is documented.',
)
redactCase(
  'R04b',
  'empty secret placeholder false positive',
  'Set api_key= in this example.',
  'Set api_key= in this example.',
)
redactCase(
  'R05',
  'quoted JSON secret field',
  '{"api_key":"synthetic_value_123","x-api-key":"synthetic_value_456"}',
  '{"api_key":"[REDACTED_SECRET]","x-api-key":"[REDACTED_SECRET]"}',
)
redactCase(
  'R06',
  'root home path',
  'Read /root/.ssh/id_ed25519 before rotating it.',
  'Read [REDACTED_PATH] before rotating it.',
)
redactCase(
  'R07',
  'declared unquoted spaced path limitation',
  'Saved C:\\Users\\Alice Smith\\salary-2027.csv.',
  'Saved [REDACTED_PATH].',
)
redactCase(
  'R08',
  'control: all four detector families',
  'Connect 198.51.100.77, /Users/lin/export.csv, lin@private.invalid, ghp_SYNTHETIC_ONLY',
  'Connect [REDACTED_IP], [REDACTED_PATH], [REDACTED_EMAIL], [REDACTED_SECRET]',
)
redactCase(
  'R09',
  'control: private PEM without END consumes remainder',
  '-----BEGIN PRIVATE KEY-----\nSYNTHETIC_BODY_ONLY',
  '[REDACTED_SECRET]',
)
redactCase(
  'R10',
  'first-octet-zero address skipped',
  'Synthetic route uses 0.10.20.30 as its address.',
  'Synthetic route uses [REDACTED_IP] as its address.',
)

const baseline = baseRow()
auditCase(
  'A01',
  'control: baseline timestamp row is GO',
  [baseline],
  r => r.verdict === 'GO' && r.score === 100,
  {verdict: 'GO', score: 100, p0: 0, rules: []},
)

const lowerRole = baseRow()
lowerRole.turns[0].role = 'user'
lowerRole.turns[1].tool_calls[0].started_at = '2026-01-01T09:59:50Z'
lowerRole.turns[1].tool_calls[0].finished_at = '2026-01-01T09:59:51Z'
auditCase(
  'A02',
  'control: lowercase user anchors causality',
  [lowerRole],
  r => r.verdict === 'HOLD' && r.findings.some(f => f.rule_id === 'R01-BEFORE-USER'),
  {verdict: 'HOLD', rulesIncludes: 'R01-BEFORE-USER'},
)

const typoRole = structuredClone(lowerRole)
typoRole.turns[0].role = 'User'
auditCase(
  'A03',
  'unrecognized role bypasses user anchor',
  [typoRole],
  r => r.verdict === 'HOLD',
  {verdict: 'HOLD', reason: 'unrecognized role must not silently disable causality'},
)

const statusConflict = baseRow()
statusConflict.overall_status = 'success'
statusConflict.unresolved_items = []
statusConflict.turns[1].tool_calls[0].status = 'failed'
statusConflict.turns[1].tool_calls[0].content = ''
statusConflict.turns[1].tool_calls[0].http_status = 503
statusConflict.turns[1].tool_calls[0].error_snippet = 'Synthetic upstream 503'
auditCase(
  'A04',
  'R05 misses failure when unresolved_items is empty',
  [statusConflict],
  r => r.findings.some(f => f.rule_id === 'R05-STATUS-CONFLICT'),
  {rulesIncludes: 'R05-STATUS-CONFLICT'},
)

const wrongContentType = baseRow()
wrongContentType.turns[1].tool_calls[0].content = {hidden: 'synthetic object'}
auditCase(
  'A05',
  'wrong field type silently becomes empty content',
  [wrongContentType],
  r => 'parse' in r,
  {parse: 'error for non-string content'},
)

const invalidMetrics = baseRow()
invalidMetrics.turns[1].tool_calls[0].content = '[truncated]'
auditCase(
  'A06',
  'invalid content counted as valid document metrics',
  [invalidMetrics],
  r => r.unique_valid_docs === 0 && r.valid_content_bytes === 0,
  {unique_valid_docs: 0, valid_content_bytes: 0},
)

const rowOne = baseRow()
rowOne.id = 'synthetic_one'
rowOne.turns[1].tool_calls[0].call_id = 'call_one'
rowOne.referenced_call_ids = ['call_one']
const rowTwo = baseRow()
rowTwo.id = 'synthetic_two'
rowTwo.turns[1].tool_calls[0].call_id = 'call_two'
rowTwo.referenced_call_ids = ['call_two']
auditCase(
  'A07',
  'control: identical bodies across trajectories count independently',
  [rowOne, rowTwo],
  r => r.verdict === 'GO' &&
    r.unique_valid_docs === 2 &&
    !r.findings.some(f => f.rule_id === 'R04-DUP-CONTENT'),
  {verdict: 'GO', unique_valid_docs: 2, rules: []},
)

const httpConflict = baseRow()
httpConflict.turns[1].tool_calls[0].http_status = 500
auditCase(
  'A08',
  'success call with HTTP 500 is accepted',
  [httpConflict],
  r => r.findings.some(f => f.rule_id.startsWith('R05-')),
  {rulesIncludesAny: 'R05-*'},
)

const assistantOnly = baseRow()
assistantOnly.referenced_call_ids = ['call_a']
assistantOnly.turns = [assistantOnly.turns[1]]
assistantOnly.turns[0].tool_calls[0].started_at = '2026-01-01T09:00:00Z'
assistantOnly.turns[0].tool_calls[0].finished_at = '2026-01-01T09:00:01Z'
auditCase(
  'A09',
  'assistant-only call before any prompt passes',
  [assistantOnly],
  r => r.verdict === 'HOLD',
  {verdict: 'HOLD', reason: 'no user anchor exists for the required order'},
)

const badStatusValue = baseRow()
badStatusValue.overall_status = 'green'
auditCase(
  'A10',
  'unknown overall_status value is accepted',
  [badStatusValue],
  r => 'parse' in r || r.verdict === 'HOLD',
  {acceptedOrRejected: 'reject unknown status'},
)

const badIndex = baseRow()
badIndex.turns[0].turn_index = 5
badIndex.turns[1].turn_index = 1
auditCase(
  'A11',
  'inconsistent turn_index values are ignored',
  [badIndex],
  r => 'parse' in r || r.verdict === 'HOLD',
  {acceptedOrRejected: 'reject inconsistent turn indexes'},
)

const bomRaw = '\uFEFF' + JSON.stringify(baseRow()) + '\r\n'
const bomReport = audit(bomRaw)
results.push({
  id: 'A12',
  area: 'UTF-8 BOM accepted by CLI but rejected by direct parser',
  kind: 'audit',
  expected: {verdict: 'GO', score: 100},
  actual: bomReport === '' ? {parse: 'error-or-empty'} : summarize(JSON.parse(bomReport)),
  pass: bomReport !== '' && JSON.parse(bomReport).verdict === 'GO',
})

console.log(JSON.stringify(results, null, 2))


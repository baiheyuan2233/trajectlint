import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

// Regression suite for default email domain exemption policy (review-6367f79 P0).
// Real organization domains (e.g. ietf.org, w3.org) MUST NOT be exempted by default.
// Only RFC 2606 reserved example domains (example.com, example.org, example.net)
// and non-email org URLs are preserved by default.

const dir = mkdtempSync(join(tmpdir(), 'tl-policy-email-'))
const baseFixture = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8')

function runCase(id, field, value, expectPolicy) {
  const row = JSON.parse(baseFixture)
  if (field === 'turn.content') {
    row.turns[0].content = `${row.turns[0].content} ${value}`
  } else if (field === 'url') {
    row.turns[1].tool_calls[0].url = value
  } else if (field === 'content') {
    row.turns[1].tool_calls[0].content = `${row.turns[1].tool_calls[0].content} ${value}`
  } else if (field === 'error_snippet') {
    row.turns[1].tool_calls[0].error_snippet = value
  } else if (field === 'unresolved_items') {
    row.overall_status = 'partial'
    row.unresolved_items = [value]
  }
  const dest = join(dir, `${id}.jsonl`)
  const p = spawnSync(
    process.execPath,
    ['cli.mjs', '--provenance-strict', '-', '--redact', dest],
    {input: JSON.stringify(row), encoding: 'utf8'},
  )
  if (p.error) throw p.error
  const report = JSON.parse(p.stdout || p.stderr)
  const written = existsSync(dest)
  const disk = written ? readFileSync(dest, 'utf8') : ''
  const rawOut = p.stdout + p.stderr
  if (expectPolicy === 'redact') {
    const residual = written && disk.includes(value)
    const echo = rawOut.includes(value)
    const pass =
      p.status === 0 &&
      report.before?.verdict === 'HOLD' &&
      report.after?.verdict === 'GO' &&
      report.verdict === 'GO' &&
      written &&
      !residual &&
      !echo
    return {id, field, expectPolicy, pass, exit: p.status, before: report.before?.verdict, after: report.after?.verdict, written, residual, echo}
  } else {
    const preserved = written && disk.includes(value)
    const pass =
      p.status === 0 &&
      report.before?.verdict === 'GO' &&
      report.after?.verdict === 'GO' &&
      report.verdict === 'GO' &&
      preserved
    return {id, field, expectPolicy, pass, exit: p.status, before: report.before?.verdict, after: report.after?.verdict, written, residual: false, echo: false, preserved}
  }
}

try {
  const cases = [
    ['ietf-turn', 'turn.content', 'synthetic-review-636@ietf.org', 'redact'],
    ['ietf-upper', 'turn.content', 'SYNTHETIC-REVIEW@IETF.ORG', 'redact'],
    ['ietf-sub', 'turn.content', 'synthetic@sub.ietf.org', 'redact'],
    ['w3-turn', 'turn.content', 'synthetic-review-636@w3.org', 'redact'],
    ['w3-sub', 'turn.content', 'synthetic@team.w3.org', 'redact'],
    ['lookalike-prefix', 'turn.content', 'user@notietf.org', 'redact'],
    ['lookalike-suffix', 'turn.content', 'user@ietf.org.evil.test', 'redact'],
    ['trace-invalid', 'turn.content', 'synthetic-review-636@trace.invalid', 'redact'],
    ['ietf-url', 'url', 'https://ietf.org/rfc/rfc9110.txt?owner=synthetic@ietf.org', 'redact'],
    ['w3-content', 'content', 'synthetic@w3.org', 'redact'],
    ['ietf-error', 'error_snippet', 'err synthetic@ietf.org', 'redact'],
    ['w3-unresolved', 'unresolved_items', 'pending synthetic@w3.org', 'redact'],
    ['rfc2606-example-org', 'turn.content', 'synthetic-review-636@example.org', 'preserve'],
    ['org-url-ietf', 'url', 'https://ietf.org/rfc/rfc9110.txt', 'preserve'],
    ['org-url-w3', 'url', 'https://www.w3.org/TR/', 'preserve'],
  ]
  const results = cases.map(([id, field, value, pol]) => runCase(id, field, value, pol))
  console.log(JSON.stringify(results, null, 2))
} finally {
  rmSync(dir, {recursive: true, force: true})
}

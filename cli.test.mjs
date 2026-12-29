import {test} from 'node:test'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {readFileSync, mkdtempSync, rmSync, existsSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

const sample = readFileSync('examples/demo.jsonl','utf8')
function run(status, args, input='') {
  const result = spawnSync(process.execPath, ['cli.mjs', ...args], {input,encoding:'utf8'})
  assert.equal(result.status,status,result.stderr)
  assert.doesNotMatch(result.stdout+result.stderr,/fake_sentinel|192\.168\.1\.25|5\.3\.2\.1/)
  return JSON.parse(status===2 ? result.stderr : result.stdout)
}

test('CLI checks files, stdin, unsupported schemas and OTLP', () => {
  run(1,['examples/demo.jsonl'])
  run(1,['--otlp','examples/otlp.json'])
  run(1,['-'],'\n')
  run(1,['-'],'{"id":"t","turns":[]}')
  run(2,['-'],'{fake_sentinel')
  run(2,['-'],sample.replace('"id":','"unexpected":true,"id":'))
})

test('write only on GO, never overwrite, recheck saved copy', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const dest = join(dir,'clean.jsonl')
  const args = ['-','--redact',dest]
  run(1,args,sample.replace('10:00:05Z','11:00:05Z'))
  assert.equal(existsSync(dest),false)
  const r = run(0,args,sample)
  assert.equal(r.before.verdict,'HOLD')
  assert.equal(r.after.verdict,'GO')
  const clean = readFileSync(dest,'utf8')
  assert.match(clean,/Section 5\.3\.2\.1 IP \[REDACTED_IP\]/)
  assert.doesNotMatch(clean,/fake_sentinel/)
  run(0,[dest])
  run(2,args,sample)
  assert.equal(readFileSync(dest,'utf8'),clean)
})

test('apply all four detectors to each supported text field', () => {
  for (const field of ['url','content','error_snippet']) {
    const row = JSON.parse(sample)
    const call = row.turns[1].tool_calls[1]
    call.error_snippet = '404'
    call[field] = '192.168.1.25 fake_sentinel@private.test /home/fake_sentinel/key ghp_fake_sentinel'
    const result = run(1,['-'],JSON.stringify(row))
    assert.equal(result.p0_count,4)
    assert.ok(result.findings.every(f=>f.location.endsWith('.'+field)))
  }
})

test('package name alone passes, a credential in the same message blocks', () => {
  const row = JSON.parse(sample)
  const call = row.turns[1].tool_calls[1]
  call.error_snippet = 'sk-learn tutorial'
  run(0,['-'],JSON.stringify(row))
  call.error_snippet += ' Bearer sk-learn'
  run(1,['-'],JSON.stringify(row))
})

test('redaction cannot erase an integrity blocker', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const dest = join(dir,'blocked.jsonl')
  const row = JSON.parse(sample)
  row.turns[1].tool_calls[0].content += ' sk-demo[truncated]'
  const result = run(1,['-','--redact',dest],JSON.stringify(row))
  assert.equal(result.written,false)
  assert.equal(existsSync(dest),false)
})

test('truncated PEM blocks write; multiline JSON secret redacts cleanly with BOM support', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))

  // 1. Truncated PEM must remain HOLD and never write output file
  const pemDest = join(dir,'pem_blocked.jsonl')
  const pemRow = JSON.parse(sample)
  pemRow.turns[1].tool_calls[1].error_snippet = '-----BEGIN PRIVATE KEY-----\nLEAKED_BODY_LINE_777'
  const pemRes = run(1,['-','--redact',pemDest],JSON.stringify(pemRow))
  assert.equal(pemRes.written,false)
  assert.equal(existsSync(pemDest),false)

  // 2. Multiline nested JSON secret + leading UTF-8 BOM redacts cleanly with BOM support
  const mlDest = join(dir,'ml_clean.jsonl')
  const mlRow = JSON.parse(sample)
  mlRow.turns[1].tool_calls[1].error_snippet = '{\r\n\t"nested": {\n\t\t"api_key"\r\n:\n\t"fake_sentinel_ml_999"\n\t}\n}'
  const mlRes = run(0,['-','--redact',mlDest],'\uFEFF'+JSON.stringify(mlRow))
  assert.equal(mlRes.written,true)
  const written = readFileSync(mlDest,'utf8')
  assert.doesNotMatch(written,/fake_sentinel_ml_999/)
})

test('recursive JSON values, unclosed containers, log URLs, and Bearer log context', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))

  // 1. Unclosed JSON array and object must HOLD and never write
  for (const [tag, snippet] of [
    ['open-arr', '{"api_key":["fake_sentinel_arr"'],
    ['open-obj', '{"api_key":{"first":"fake_sentinel_obj"'],
  ]) {
    const dest = join(dir, tag + '.jsonl')
    const row = JSON.parse(sample)
    row.turns[1].tool_calls[1].error_snippet = snippet
    const res = run(1, ['-','--redact',dest], JSON.stringify(row))
    assert.equal(res.verdict, 'HOLD')
    assert.equal(res.written, false)
    assert.equal(existsSync(dest), false)
  }

  // 2. Numeric, mixed-array, and nested JSON preserve valid JSON structure and distinct keys
  for (const [tag, snippet, check] of [
    ['numeric', '{"api_key":78652914}', obj => assert.equal(obj.api_key, '[REDACTED_SECRET]')],
    ['mixed', '{"api_key":["fake_sentinel_mix",78652913]}', obj => assert.deepEqual(obj.api_key, ['[REDACTED_SECRET]','[REDACTED_SECRET]'])],
    ['nested', '{"api_key":{"primary":"fake_sentinel_1","backup":"fake_sentinel_2"}}', obj => assert.deepEqual(obj.api_key, {primary:'[REDACTED_SECRET]',backup:'[REDACTED_SECRET]'})],
  ]) {
    const dest = join(dir, tag + '.jsonl')
    const row = JSON.parse(sample)
    row.turns[1].tool_calls[1].error_snippet = snippet
    const res = run(0, ['-','--redact',dest], JSON.stringify(row))
    assert.equal(res.before.verdict, 'HOLD')
    assert.equal(res.written, true)
    const rawOut = readFileSync(dest, 'utf8')
    assert.doesNotMatch(rawOut, /78652913|78652914|fake_sentinel/)
    const parsedSnippet = JSON.parse(JSON.parse(rawOut).turns[1].tool_calls[1].error_snippet)
    check(parsedSnippet)
  }

  // 3. Prefixed log URL IPv4 and Bearer token followed by English word are redacted
  const logDest = join(dir, 'log_ctx.jsonl')
  const logRow = JSON.parse(sample)
  logRow.turns[1].tool_calls[1].error_snippet = 'request=https://example.invalid/lookup/192.0.2.83 Bearer fake_sentinel_tok expired'
  const logRes = run(0, ['-','--redact',logDest], JSON.stringify(logRow))
  assert.equal(logRes.before.verdict, 'HOLD')
  assert.equal(logRes.written, true)
  const logOut = JSON.parse(readFileSync(logDest, 'utf8')).turns[1].tool_calls[1].error_snippet
  assert.equal(logOut, 'request=https://example.invalid/lookup/[REDACTED_IP] [REDACTED_SECRET] expired')
})

test('quarter14 regressions: partial masks, escaped JSON keys, and short pins leave zero disk residual', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-q14-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))

  // 1. Partial mask, escaped key, and short pin must be caught, redacted, and leave zero residual on disk
  for (const [tag, field, snippet, marker, check] of [
    ['partial-mask', 'error_snippet', '{"api_key":"[REDACTED]TEST-A2"}', 'TEST-A2', v => assert.equal(JSON.parse(v).api_key, '[REDACTED_SECRET]')],
    ['escaped-key', 'error_snippet', '{"api\\u005fkey":"TEST-A3"}', 'TEST-A3', v => assert.equal(JSON.parse(v)['api_key'], '[REDACTED_SECRET]')],
    ['short-pin', 'error_snippet', 'password=527', '527', v => assert.equal(v, '[REDACTED_SECRET]')],
    ['short-pin-url', 'url', 'https://example.invalid/?password=527&view=a', '527', v => assert.equal(v, 'https://example.invalid/?password=[REDACTED_SECRET]&view=a')],
  ]) {
    const dest = join(dir, tag + '.jsonl')
    const row = JSON.parse(sample)
    row.turns[1].tool_calls[1].error_snippet = 'HTTP 404'
    row.turns[1].tool_calls[1][field] = snippet
    const p = spawnSync(process.execPath, ['cli.mjs', '-', '--redact', dest], {input: JSON.stringify(row), encoding: 'utf8'})
    assert.equal(p.status, 0, p.stdout + p.stderr)
    assert.ok(!(p.stdout + p.stderr).includes(marker))
    const report = JSON.parse(p.stdout)
    assert.equal(report.before.verdict, 'HOLD')
    assert.equal(report.after.verdict, 'GO')
    assert.equal(report.written, true)
    const rawOut = readFileSync(dest, 'utf8')
    assert.ok(!rawOut.includes(marker))
    const parsedOut = JSON.parse(rawOut).turns[1].tool_calls[1][field]
    check(parsedOut)
  }

  // 2. Unclosed container under an escaped sensitive key must HOLD and refuse to write
  const openDest = join(dir, 'escaped-open.jsonl')
  const openRow = JSON.parse(sample)
  openRow.turns[1].tool_calls[1].error_snippet = '{"api\\u005fkey":{"slot":"TEST-A9"'
  const openP = spawnSync(process.execPath, ['cli.mjs', '-', '--redact', openDest], {input: JSON.stringify(openRow), encoding: 'utf8'})
  assert.equal(openP.status, 1, openP.stdout + openP.stderr)
  assert.ok(!(openP.stdout + openP.stderr).includes('TEST-A9'))
  const openReport = JSON.parse(openP.stdout)
  assert.equal(openReport.verdict, 'HOLD')
  assert.equal(openReport.written, false)
  assert.equal(existsSync(openDest), false)
})

test('spacing84 regressions: spaces/tabs after = redact cleanly, EOL empties preserve, ambiguous prose blocks', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-sp84-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))

  // 1. Space, Tab, and consecutive spaces after '=' must redact with zero disk residual
  for (const [tag, snippet, marker] of [
    ['space', 'password= 527', '527'],
    ['key-space', 'api_key= DemoValue8432', 'DemoValue8432'],
    ['tab', 'password=\t527', '527'],
    ['multi-space', 'api_key=   DemoValue8432', 'DemoValue8432'],
  ]) {
    const dest = join(dir, tag + '.jsonl')
    const row = JSON.parse(sample)
    row.turns[1].tool_calls[1].error_snippet = snippet
    const p = spawnSync(process.execPath, ['cli.mjs', '-', '--redact', dest], {input: JSON.stringify(row), encoding: 'utf8'})
    assert.equal(p.status, 0, p.stdout + p.stderr)
    assert.ok(!(p.stdout + p.stderr).includes(marker))
    const report = JSON.parse(p.stdout)
    assert.equal(report.before.verdict, 'HOLD')
    assert.equal(report.after.verdict, 'GO')
    assert.equal(report.written, true)
    const rawOut = readFileSync(dest, 'utf8')
    assert.ok(!rawOut.includes(marker))
    assert.equal(JSON.parse(rawOut).turns[1].tool_calls[1].error_snippet, '[REDACTED_SECRET]')
  }

  // 2. Trailing empty and empty prose assignment preserve verbatim
  for (const [tag, snippet] of [
    ['eol-spaces', 'password=   '],
    ['prose', 'Set api_key= in this example.'],
  ]) {
    const dest = join(dir, tag + '.jsonl')
    const row = JSON.parse(sample)
    row.turns[1].tool_calls[1].error_snippet = snippet
    const p = spawnSync(process.execPath, ['cli.mjs', '-', '--redact', dest], {input: JSON.stringify(row), encoding: 'utf8'})
    assert.equal(p.status, 0, p.stdout + p.stderr)
    const report = JSON.parse(p.stdout)
    assert.equal(report.before.verdict, 'GO')
    assert.equal(report.written, true)
    assert.equal(JSON.parse(readFileSync(dest, 'utf8')).turns[1].tool_calls[1].error_snippet, snippet)
  }

  // 3. Ambiguous mid-sentence lowercase candidate must HOLD and refuse to write
  const ambDest = join(dir, 'ambiguous.jsonl')
  const ambRow = JSON.parse(sample)
  ambRow.turns[1].tool_calls[1].error_snippet = 'Set password= mypass in this example.'
  const ambP = spawnSync(process.execPath, ['cli.mjs', '-', '--redact', ambDest], {input: JSON.stringify(ambRow), encoding: 'utf8'})
  assert.equal(ambP.status, 1, ambP.stdout + ambP.stderr)
  assert.ok(!(ambP.stdout + ambP.stderr).includes('mypass'))
  const ambReport = JSON.parse(ambP.stdout)
  assert.equal(ambReport.verdict, 'HOLD')
  assert.equal(ambReport.written, false)
  assert.equal(existsSync(ambDest), false)
})

test('CLI --provenance-strict catches cross-turn future evidence and refuses write on --redact', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-prov-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))

  const future = JSON.stringify({
    id: 'future_cli_case',
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: ['call_1', 'call_2'],
    turns: [
      {turn_index: 1, role: 'user', timestamp: '2026-12-29T10:00:00Z', content: 'Check A and B.'},
      {
        turn_index: 2,
        role: 'assistant',
        timestamp: '2026-12-29T10:00:04Z',
        content: 'Answer citing future call.',
        citations: [{claim_id: 'SENTINEL_CLAIM_CLI', call_ids: ['call_2'], role: 'supporting'}],
        tool_calls: [{
          call_id: 'call_1', tool_name: 'http_fetch', url: 'https://docs.invalid/a',
          status: 'success', started_at: '2026-12-29T10:00:01Z', finished_at: '2026-12-29T10:00:03Z',
          http_status: 200, content: 'Synthetic document A body exceeding sixty-four UTF-8 bytes cleanly for CLI provenance test.',
        }],
      },
      {turn_index: 3, role: 'user', timestamp: '2026-12-29T10:00:10Z', content: 'Continue.'},
      {
        turn_index: 4,
        role: 'assistant',
        timestamp: '2026-12-29T10:00:15Z',
        content: 'Fetched B.',
        citations: [{call_ids: ['call_2']}],
        tool_calls: [{
          call_id: 'call_2', tool_name: 'http_fetch', url: 'https://docs.invalid/b',
          status: 'success', started_at: '2026-12-29T10:00:11Z', finished_at: '2026-12-29T10:00:13Z',
          http_status: 200, content: 'Synthetic document B body exceeding sixty-four UTF-8 bytes cleanly for CLI provenance test.',
        }],
      },
    ],
  })

  // Legacy mode reproduces GO
  const legacyRes = run(0, ['-'], future)
  assert.equal(legacyRes.verdict, 'GO')

  // Strict provenance HOLDs, pinpoints turn[2].citations[1].call[1], refuses write, and never echoes raw IDs
  const dest = join(dir, 'blocked_future.jsonl')
  const p = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '-', '--redact', dest], {input: future, encoding: 'utf8'})
  assert.equal(p.status, 1, p.stdout + p.stderr)
  assert.ok(!(p.stdout + p.stderr).includes('SENTINEL_CLAIM_CLI'))
  assert.ok(!(p.stdout + p.stderr).includes('call_2'))
  const report = JSON.parse(p.stdout)
  assert.equal(report.verdict, 'HOLD')
  assert.equal(report.written, false)
  assert.equal(existsSync(dest), false)
  assert.ok(report.before.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE' && f.location === 'turn[2].citations[1].call[1]'))
  assert.equal(report.before.provenance.failed_citations, 1)
  assert.equal(report.before.provenance.verified_citations, 1)
})

test('review-28dfc2e: 12 new boundary, timezone, lifecycle, batch, and empty-ID provenance cases', t => {
  const dir = mkdtempSync(join(tmpdir(),'trajectlint-new12-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const ts = n => '2026-12-29T10:00:' + String(n).padStart(2, '0') + 'Z'
  function base() {
    const pair = (i, n) => [
      {role: 'user', timestamp: ts(n), content: 'Read paper'},
      {
        role: 'assistant',
        timestamp: ts(n + 5),
        content: 'Based on evidence',
        citations: [{call_ids: ['call_' + i]}],
        tool_calls: [{
          call_id: 'call_' + i,
          tool_name: 'http_fetch',
          url: 'https://docs.invalid/' + i,
          status: 'success',
          started_at: ts(n + 1),
          finished_at: ts(n + 3),
          http_status: 200,
          content: 'Long enough original evidence for the retrieved document. '.repeat(6) + i,
        }],
      },
    ]
    return {id: 'fixture', turns: [...pair(1, 0), ...pair(2, 10)]}
  }

  const cases = [
    ['equal-answer', (a, b, c) => Object.assign(c, {execution_mode: 'async', delivered_at: ts(5)}), {exit: 0, verdict: 'GO', disk: true, tot: 2, ver: 2, unv: 0, fail: 0, rules: []}],
    ['equal-finish', (a, b, c) => { c.delivered_at = ts(3) }, {exit: 0, verdict: 'GO', disk: true, tot: 2, ver: 2, unv: 0, fail: 0, rules: []}],
    ['one-ms-late', (a, b, c) => { c.delivered_at = ts(5).replace('Z', '.001Z') }, {exit: 1, verdict: 'HOLD', disk: false, tot: 2, ver: 1, unv: 0, fail: 1, rules: ['R08-FUTURE-EVIDENCE']}],
    ['offset-equal', (a, b, c) => { c.delivered_at = '2026-12-29T18:00:05+08:00' }, {exit: 0, verdict: 'GO', disk: true, tot: 2, ver: 2, unv: 0, fail: 0, rules: []}],
    ['explicit-sync-equal', (a, b, c) => Object.assign(c, {execution_mode: 'sync', delivered_at: ts(3)}), {exit: 1, verdict: 'HOLD', disk: false, tot: 2, ver: 1, unv: 0, fail: 1, rules: ['R08-INVALID-ASYNC-LIFECYCLE']}],
    ['cycle-self', (a, b, c) => { c.retry_of = c.call_id }, {exit: 1, verdict: 'HOLD', disk: false, tot: 2, ver: 2, unv: 0, fail: 0, rules: ['R08-RETRY-CYCLE']}],
    ['short-reference', (a, b) => { delete b.citations; b.cited_call_ids = ['call_1'] }, {exit: 0, verdict: 'GO', disk: true, tot: 2, ver: 2, unv: 0, fail: 0, rules: []}],
    ['blank-id', (a, b, c) => { c.call_id = ''; a.citations[0].call_ids = [''] }, {exit: 2, disk: false}],
    ['space-id', (a, b, c) => { c.call_id = '   '; a.citations[0].call_ids = ['   '] }, {exit: 2, disk: false}],
    ['batch-missing', (a, b, c, d, r) => [r, {id: 'other', turns: [r.turns[0]]}], {exit: 1, verdict: 'HOLD', disk: false, tot: 2, ver: 2, unv: 0, fail: 0, rules: ['R08-UNVERIFIABLE-EVIDENCE']}],
    ['batch-isolated', (a, b, c, d, r) => [r, JSON.parse(JSON.stringify(r).replaceAll('call_1', 'other1').replaceAll('call_2', 'other2').replace('fixture', 'other'))], {exit: 0, verdict: 'GO', disk: true, tot: 4, ver: 4, unv: 0, fail: 0, rules: []}],
    ['no-answer-alone', (a, b, c, d, r) => { r.turns.length = 1 }, {exit: 1, verdict: 'HOLD', disk: false, tot: 0, ver: 0, unv: 0, fail: 0, rules: ['R08-UNVERIFIABLE-EVIDENCE']}],
  ]

  for (const [name, mutate, exp] of cases) {
    let row = base()
    const a = row.turns[1], b = row.turns[3]
    const ret = mutate(a, b, a.tool_calls[0], b.tool_calls[0], row)
    if (Array.isArray(ret)) row = ret
    const dest = join(dir, name + '.jsonl')
    const input = (Array.isArray(row) ? row : [row]).map(v => JSON.stringify(v)).join('\n')
    const p = spawnSync(process.execPath, ['cli.mjs', '--provenance-strict', '-', '--redact', dest], {input, encoding: 'utf8'})
    assert.equal(p.status, exp.exit, `${name}: expected exit ${exp.exit}, got ${p.status} (${p.stdout}${p.stderr})`)
    assert.equal(existsSync(dest), exp.disk, `${name}: disk existence mismatch`)
    if (exp.exit !== 2) {
      const report = JSON.parse(p.stdout)
      assert.equal(report.verdict, exp.verdict, `${name}: verdict mismatch`)
      const prov = report.before.provenance
      assert.equal(prov.total_citations, exp.tot, `${name}: total_citations`)
      assert.equal(prov.verified_citations, exp.ver, `${name}: verified_citations`)
      assert.equal(prov.unverifiable_citations, exp.unv, `${name}: unverifiable_citations`)
      assert.equal(prov.failed_citations, exp.fail, `${name}: failed_citations`)
      assert.equal(prov.verified_citations + prov.unverifiable_citations + prov.failed_citations, prov.total_citations, `${name}: three-state sum`)
      assert.deepEqual(report.before.findings.map(f => f.rule_id), exp.rules, `${name}: rules`)
    }
  }
})

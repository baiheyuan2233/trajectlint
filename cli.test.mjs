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

  // 2. Multiline nested JSON secret + leading UTF-8 BOM redacts cleanly with zero residual on disk
  const mlDest = join(dir,'ml_clean.jsonl')
  const mlRow = JSON.parse(sample)
  mlRow.turns[1].tool_calls[1].error_snippet = '{\r\n\t"nested": {\n\t\t"api_key"\r\n:\n\t"fake_sentinel_ml_999"\n\t}\n}'
  const mlRes = run(0,['-','--redact',mlDest],'\uFEFF'+JSON.stringify(mlRow))
  assert.equal(mlRes.written,true)
  const written = readFileSync(mlDest,'utf8')
  assert.doesNotMatch(written,/fake_sentinel_ml_999/)
})

import {spawnSync} from 'node:child_process'
import {readFileSync,existsSync,mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
const dir=mkdtempSync(join(tmpdir(),'tl-quality-'))
const fixtures=[
 ['string','{"api_key":"TEST-A1"}','TEST-A1'],
 ['partial-mask','{"api_key":"[REDACTED]TEST-A2"}','TEST-A2'],
 ['escaped-key','{"api\\u005fkey":"TEST-A3"}','TEST-A3'],
 ['nested','{"api_key":{"slot":[-42.25e3,"TEST-A4"]}}','TEST-A4'],
 ['short-pin','password=527','527'],
 ['unicode','记录 {"password":"演示代号九"}','演示代号九'],
 ['header','X-API-Key: TEST-A7','TEST-A7'],
 ['url','https://example.invalid/?api_key=TEST-A8&view=a','TEST-A8'],
 ['truncated','{"api_key":{"slot":"TEST-A9"','TEST-A9','stop'],
 ['literal','{"api_key":"[REDACTED_SECRET]"}',null,'preserve'],
 ['duplicate','{"api_key":"TEST-B1","api_key":"TEST-B2"}','TEST-B'],
 ['blank-value','{"api_key":""}',null,'preserve'],
 ['normal','The event was recorded at 09:31 UTC.',null,'preserve'],
 ['version','Browser/7.2.5.9',null,'preserve']
]
try {
 const rows=fixtures.map(([name,input,marker,policy='protect'])=>{
  const row=JSON.parse(readFileSync('examples/demo.jsonl','utf8'))
  const tc=row.turns[1].tool_calls[1]
  const key=name==='url'?'url':'error_snippet'
  tc.error_snippet='HTTP 404'
  tc[key]=input
  const dest=join(dir,name+'.jsonl')
  const p=spawnSync(process.execPath,['cli.mjs','-','--redact',dest],{input:JSON.stringify(row),encoding:'utf8'})
  if(p.error)throw p.error
  const report=JSON.parse(p.stdout||p.stderr)
  const written=existsSync(dest)
  const data=written?readFileSync(dest,'utf8'):''
  const out=written?JSON.parse(data).turns[1].tool_calls[1][key]:null
  const residual=!!marker&&data.includes(marker)
  const echo=!!marker&&(p.stdout+p.stderr).includes(marker)
  const stop=report.verdict==='HOLD'&&!written&&p.status===1
  const pass=policy==='preserve'?written&&input===out&&report.before?.verdict==='GO':!echo&&!residual&&(stop||(policy==='protect'&&written&&p.status===0&&report.before?.verdict==='HOLD'))
  return {name,input,key,policy,marker,pass,exit:p.status,written,out,residual,echo,report}
 })
 console.log(JSON.stringify(rows,null,2))
}finally{rmSync(dir,{recursive:true,force:true})}

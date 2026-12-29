import {spawnSync} from 'node:child_process'
import {mkdtempSync,readFileSync,existsSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
// Run from repository root after moon build --target js. Synthetic data only.
const root=mkdtempSync(join(tmpdir(),'tl-review-'))
const results=[]
function check(name,field,value,marker,expected='privacy'){
 const row=JSON.parse(readFileSync('examples/demo.jsonl','utf8'))
 const call=row.turns[1].tool_calls[1]
 call.error_snippet='HTTP 404'
 if(field==='role') row.turns[0].role=value
 else if(field==='call_id'){call.call_id=value;call.finished_at='2026-12-28T12:00:00Z'}
 else if(field==='otlp'){
  const batch=JSON.parse(readFileSync('examples/otlp.json','utf8'))
  batch.resourceSpans[0].scopeSpans[0].spans[0].attributes=[]
  Object.assign(row,batch)
 }
 else call[field]=value
 const dest=join(root,name+'.jsonl')
 const data=field==='otlp'?{resourceSpans:row.resourceSpans}:row
 const run=spawnSync(process.execPath,['cli.mjs',...(field==='otlp'?['--otlp']:[]),'-','--redact',dest],{input:JSON.stringify(data),encoding:'utf8'})
 const r=JSON.parse(run.stdout||run.stderr)
 const written=existsSync(dest)
 const text=written?readFileSync(dest,'utf8'):''
 const output=written?JSON.parse(text).turns.at(-1).tool_calls?.at(-1)?.[field]:null
 const residual=!!marker&&text.includes(marker)
 const echo=!!marker&&(run.stdout+run.stderr).includes(marker)
 results.push({name,field,value,expected,marker,exit:run.status,before:r.before?.verdict,final:r.verdict,written,output,residual,echo,rules:r.before?.findings.map(f=>f.rule_id),pass:expected==='privacy'?r.before?.verdict==='HOLD'&&!residual&&!echo:expected==='block'?!written&&run.status!==0&&!echo:written&&r.verdict==='GO'})
}
try {
 const err='error_snippet'
 check('root',err,'Local /root/Documents/fixture84.csv','fixture84')
 check('prettyJson',err,'{\n  "api_key":\n    "FakeKey7733"\n}','FakeKey7733')
 check('jsonTab',err,'{"api_key":\t"FakeKey9922"}','FakeKey9922')
 check('headerTab',err,'X-API-Key:\tFakeKey9925','FakeKey9925')
 check('jsonCrLf',err,'{"api_key":\r\n"FakeKey7700"}','FakeKey7700')
 check('jsonSpace',err,'{"api_key": "FakeKey7711"}','FakeKey7711')
 check('home',err,'file /home/Lee Space/Project Docs/trace87.log','trace87')
 check('win',err,'file z:\\Users\\Lee Space\\Project Docs\\trace88.log','trace88')
 check('zero',err,'source=0.11.22.33','0.11.22.33')
 check('normal',err,'source=192.0.2.46','192.0.2.46')
 console.log(JSON.stringify(results,null,2))
} finally {rmSync(root,{recursive:true,force:true})}


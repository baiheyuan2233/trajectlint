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
 check('drive','content','P:\\Users\\Taylor Park\\private66.csv','private66')
 check('slash',err,'M:/Users/Dev42/payroll77','payroll77')
 check('partialPEM',err,'-----BEGIN PRIVATE KEY-----\nFICTITIOUS79','FICTITIOUS79')
 check('bearerTab',err,'Authorization: Bearer\tDummyMarker99','DummyMarker99')
 check('header',err,'API-Key: ToyHeader47','ToyHeader47')
 check('email',err,'Contact team43@office.invalid','team43')
 check('ipv4url','url','https://192.0.2.99/test','192.0.2.99')
 check('urlMail','url','https://demo.invalid/?to=crew77@office.invalid','crew77')
 check('spaced',err,'Saved C:\\Users\\Taylor Park\\New Docs\\private88.csv.','private88')
 check('json',err,'{"api_key":"ToySynthetic77"}','ToySynthetic77')
 check('role','role','User',null,'block')
 check('badRole','role','ToyRole87','ToyRole87','block')
 check('id','call_id','ToyIdentifier53','ToyIdentifier53','block')
 check('otlpClean','otlp',null,null,'clean')
 console.log(JSON.stringify(results,null,2))
} finally {rmSync(root,{recursive:true,force:true})}

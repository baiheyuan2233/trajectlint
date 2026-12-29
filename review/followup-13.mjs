import {spawnSync} from 'node:child_process'
import {readFileSync,existsSync,mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
const folder=mkdtempSync(join(tmpdir(),'tl-4ed-'))
const cases=[
 ['open-array','{"api_key":["DemoMarker101"','DemoMarker101','stop'],
 ['open-object','{"api_key":{"first":"DemoMarker102"','DemoMarker102','stop'],
 ['open-string','{"api_key":"DemoMarker103','DemoMarker103','stop'],
 ['normal-array','{"api_key":["DemoMarker104","DemoMarker105"]}','DemoMarker10'],
 ['mixed-array','{"api_key":["DemoMarker106",78652913]}','78652913'],
 ['numeric','{"api_key":78652914}','78652914'],
 ['nested','{"api_key":{"primary":"DemoMarker107","backup":"DemoMarker108"}}','DemoMarker10','shape'],
 ['url','https://example.invalid/lookup/192.0.2.83','192.0.2.83'],
 ['log-url','request=https://example.invalid/lookup/192.0.2.83','192.0.2.83'],
 ['bearer','Bearer toycredential','toycredential'],
 ['bearer-log','Bearer toycredential expired','toycredential'],
 ['header','Authorization: Bearer toycredential expired','toycredential'],
 ['version','Client/1.2.3.4',null,'retain']
]
try{
 const results=cases.map(([name,value,marker,expect='privacy'])=>{
  const row=JSON.parse(readFileSync('examples/demo.jsonl','utf8'))
  const call=row.turns[1].tool_calls[1]
  const field=name==='url'?'url':'error_snippet'
  call.error_snippet='HTTP 404'
  call[field]=value
  const dest=join(folder,name+'.jsonl')
  const p=spawnSync(process.execPath,['cli.mjs','-','--redact',dest],{input:JSON.stringify(row),encoding:'utf8'})
  if(p.error)throw p.error
  const report=JSON.parse(p.stdout||p.stderr)
  const written=existsSync(dest)
  const data=written?readFileSync(dest,'utf8'):''
  const output=written?JSON.parse(data).turns[1].tool_calls[1][field]:null
  const residual=!!marker&&data.includes(marker)
  const echo=!!marker&&(p.stdout+p.stderr).includes(marker)
  const stop=report.verdict==='HOLD'&&!written&&p.status===1
  let shape=false
  if(name==='nested'&&written)try{shape=Object.keys(JSON.parse(output).api_key).sort().join(',')==='backup,primary'}catch{}
  const pass=expect==='stop'?stop:expect==='retain'?written&&output===value&&report.before?.verdict==='GO':report.before?.verdict==='HOLD'&&!residual&&!echo&&(stop||(written&&p.status===0&&(expect!=='shape'||shape)))
  return {name,field,value,marker,expect,pass,exit:p.status,written,residual,echo,output,report}
 })
 console.log(JSON.stringify(results,null,2))
}finally{rmSync(folder,{recursive:true,force:true})}

import {spawnSync} from 'node:child_process'
import {readFileSync,existsSync,mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
const folder=mkdtempSync(join(tmpdir(),'tl-f64-'))
const cases=[
 ['url-path','url','https://example.invalid/lookup/192.0.2.71','192.0.2.71'],
 ['url-host','url','https://192.0.2.71/lookup','192.0.2.71'],
 ['version','error_snippet','SDK/4.3.2.1',null,'retain'],
 ['lower','error_snippet','Bearer fictitiouscredentialmarker','fictitiouscredentialmarker'],
 ['lower-header','error_snippet','Authorization: Bearer fictitiouscredentialmarker','fictitiouscredentialmarker'],
 ['lower-json','error_snippet','{"authorization":"Bearer fictitiouscredentialmarker"}','fictitiouscredentialmarker'],
 ['key-array','error_snippet','{"api_key":["ToyMarker343"]}','ToyMarker343'],
 ['nested-string','error_snippet','{"auth":{"api_key":\r\n "ToyMarker344"}}','ToyMarker344'],
 ['unfinished','error_snippet','{"api_key":"ToyMarker345','ToyMarker345','stop'],
 ['truncated-pem','error_snippet','-----BEGIN PRIVATE KEY-----\nToyMarker346','ToyMarker346','stop'],
 ['earlier-success','error_snippet','HTTP 404',null,'conflict'],
 ['later-unrelated','error_snippet','HTTP 404',null,'conflict'],
 ['actual-retry','error_snippet','HTTP 404',null,'recovered']
]
try {
const results=cases.map(([name,field,value,marker,expect='privacy'])=>{
 const row=JSON.parse(readFileSync('examples/demo.jsonl','utf8'))
 const calls=row.turns[1].tool_calls
 calls[1].error_snippet='HTTP 404'
 calls[1][field]=value
 if(['conflict','recovered'].includes(expect)){
  row.overall_status='success'
  row.unresolved_items=[]
  if(name!=='earlier-success'){
    for(const key of ['started_at','finished_at']) [calls[0][key],calls[1][key]]=[calls[1][key],calls[0][key]]
    if(name==='actual-retry') calls[0].url=calls[1].url
    calls.reverse()
  }
 }
 const dest=join(folder,name+'.jsonl')
 const p=spawnSync(process.execPath,['cli.mjs','-','--redact',dest],{input:JSON.stringify(row),encoding:'utf8'})
 if(p.error)throw p.error
 const report=JSON.parse(p.stdout||p.stderr)
 const written=existsSync(dest)
 const data=written?readFileSync(dest,'utf8'):''
 const residual=!!marker&&data.includes(marker)
 const echo=!!marker&&(p.stdout+p.stderr).includes(marker)
 const rules=report.before?.findings.map(f=>f.rule_id)??[]
 const pass=expect==='conflict'?rules.includes('R05-STATUS-CONFLICT'):expect==='recovered'?report.verdict==='GO'&&!rules.includes('R05-STATUS-CONFLICT'):expect==='stop'?report.verdict==='HOLD'&&!written&&p.status===1:expect==='retain'?written&&data.includes(value)&&report.before?.verdict==='GO':report.before?.verdict==='HOLD'&&!residual&&!echo
 return {name,expect,input:row,pass,exit:p.status,written,residual,echo,report,output:written?JSON.parse(data):null}
})
console.log(JSON.stringify(results,null,2))
} finally {rmSync(folder,{recursive:true,force:true})}

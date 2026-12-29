import {spawnSync} from 'node:child_process'
import {readFileSync,existsSync,mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
const dir=mkdtempSync(join(tmpdir(),'tl-quality-'))
const fixtures=[
 ['compact','password=527','527'],
 ['space','password= 527','527'],
 ['symmetric','password = 527','527'],
 ['key-space','api_key= DemoValue8432','DemoValue8432'],
 ['key-quote','api_key= "DemoValue8432"','DemoValue8432'],
 ['prose','Set api_key= in this example.',null,'preserve']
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


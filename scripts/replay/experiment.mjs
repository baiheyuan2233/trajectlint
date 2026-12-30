// Standalone paired, synthetic, single-process experiment. No network, no model.
import {readFile,writeFile,mkdir} from 'node:fs/promises'
import {setTimeout as pause} from 'node:timers/promises'
import {createAudit} from './engine.mjs'
import {spawnSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'
const file = path=>new URL(path,import.meta.url)
const raw = await readFile(file('TrajectLint.html'),'utf8')
const engine = createAudit(Buffer.from(raw.match(/atob\('([A-Za-z0-9+/=]+)'\)/)[1],'base64'))
const input = file('samples/02-on-time.jsonl')
const reference = JSON.parse(await readFile(input,'utf8'))
const anchor=BigInt(Date.now())*1000000n, start=process.hrtime.bigint()
const now=()=>anchor+(process.hrtime.bigint()-start)
function iso(t){
 return new Date(Number(t/1000000n)).toISOString().slice(0,19)+'.'+String(t%1000000000n).padStart(9,'0')+'Z'
}
const budgets=[0,100,500]
const delays=[0,15,40,70,160,280,360,700]
const records=[]
async function one(i){
 const user=now(), begin=now()
 const data=await readFile(input,'utf8')
 assert.equal(JSON.parse(data).id,reference.id)
 const finished=now(), stock=now()
 const delivered=pause(delays[i%delays.length]).then(()=>now())
 await pause(8)
 const base=now()
 // Start both timers against the SAME delivery instead of re-running the tool.
 const replies=await Promise.all(budgets.map(async cap=>{
   if(!cap)return base
   const controller=new AbortController()
   const timer=pause(cap,null,{signal:controller.signal}).then(()=>now())
   try {return await Promise.race([delivered.then(()=>now()),timer])}
   finally {controller.abort()}
 }))
 const price=await delivered
 const rows=replies.map(at=>{
   const row=structuredClone(reference)
   row.id='trial_'+i
   const [q,a]=row.turns
   q.timestamp=iso(user)
   a.timestamp=iso(at)
   a.tool_calls.forEach((call,j)=>{
     call.call_id+='_'+i
     call.content+=' Synthetic request '+i+'.'
     call.started_at=iso(begin)
     call.finished_at=iso(finished)
     call.delivered_at=iso(j?price:stock)
     row.referenced_call_ids[j]=call.call_id
     a.citations[j].call_ids=[call.call_id]
   })
   return JSON.stringify(row)
 })
 return {base,price,replies,rows}
}
for(let wave=0;wave<4;wave++){
 records.push(...await Promise.all(Array.from({length:24},(_,i)=>one(24*wave+i))))
}
const dest=file('trials-'+Date.now()+'/')
await mkdir(dest)
const materialize=j=>records.map(r=>r.rows[j]).join('\n')+'\n'
const sim=engine.replay(materialize(0))
const results=[]
for(const [j,cap] of budgets.entries()){
 const text=materialize(j)
 const f=new URL('actual-'+cap+'.jsonl',dest)
 await writeFile(f,text)
 const strict=engine.strict(text)
 const cmd=spawnSync(process.execPath,['cli/cli.mjs','--provenance-strict',fileURLToPath(f)],{
   cwd:fileURLToPath(file('./')),encoding:'utf8',timeout:20000})
 assert.deepEqual(JSON.parse(cmd.stdout),strict)
 const late=records.filter(r=>r.replies[j]<r.price).length
 assert.equal(strict.rule_counts['R08-FUTURE-EVIDENCE']??0,late)
 const waits=records.map(r=>Number(r.replies[j]-r.base)/1e6).sort((a,b)=>a-b)
 const p=sim.policies[j]
 results.push({cap_ms:cap,simulated_late:p.late_edges,observed_late:late,
   timed_out_candidates:p.timed_out_candidates,modeled_total_ms:Number(p.modeled_total_ms),
   modeled_shifted_only_ms_upper:Number(p.wait_upper_ms),
   observed_total_extra_ms:+waits.reduce((a,b)=>a+b,0).toFixed(2),
   observed_p95_extra_ms:+waits[Math.ceil(.95*waits.length)-1].toFixed(2),
   observed_verdict:strict.verdict})
}
const report={synthetic:true,requests:records.length,concurrency_per_wave:24,waves:4,
  delivery_timer_ms:delays,base_timer_ms:8,node:process.version,platform:process.platform,
  revision:JSON.parse(await readFile(file('checksums.json'),'utf8')).git_sha,results}
console.table(results)
console.log(fileURLToPath(dest))
await writeFile(new URL('results.json',dest),JSON.stringify(report,null,2)+'\n')

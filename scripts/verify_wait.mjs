// Independent integer-nanosecond oracle, plus differential checks against a
// separately materialized JSONL batch. All identifiers are synthetic.
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {createAudit, example} from './lab/engine.mjs'
import {audit_publishable, replay_wait} from '../_build/js/release/build/cmd/bridge/bridge.js'
const html = readFileSync('_build/lab/TrajectLint.html','utf8')
const wasm = createAudit(Buffer.from(html.match(/atob\('([A-Za-z0-9+/=]+)'\)/)[1], 'base64'))
const caps = [0,100,500,2000,10000,60000]
function replay(text) {
  const raw = replay_wait(text)
  assert(!/private_marker|trace.invalid|order_demo|CNY|2026-12/.test(raw))
  const r = JSON.parse(raw)
  assert.deepEqual(wasm.replay(text),r)
  assert.deepEqual(r.policies.map(p=>p.budget_ms),caps)
  return r
}
function instant(ns) {
  const t = 6_000_000_000n + ns
  return new Date(Date.UTC(2026,11,1)+Number(t/1000000n)).toISOString().slice(0,19)+
    '.'+String(t%1000000000n).padStart(9,'0')+'Z'
}
const deltas = caps.flatMap(cap=>[-1n,0n,1n].map(t=>BigInt(cap)*1000000n+t))
let seed = 49899
for(let i=0;i<120;i++) {
  seed = (Math.imul(1664525,seed)+1013904223)>>>0
  deltas.push(BigInt(seed)*11n)
}
function trial(i) {
  const row = JSON.parse(example(5000))
  row.id = 'row_'+i
  const t = row.turns[1]
  t.content = 'private_marker'
  t.tool_calls.forEach((c,n)=>{
    c.call_id += '_'+i
    c.content += ' Trial '+i
    t.citations[n].call_ids = [c.call_id]
    row.referenced_call_ids[n] = c.call_id
  })
  t.tool_calls[1].delivered_at = instant(deltas[i])
  return row
}
const jsonl = rows=>rows.map(x=>JSON.stringify(x)).join('\n')
const rows = deltas.map((_,i)=>trial(i))
const baseline = jsonl(rows)
const sweep = replay(baseline)
assert.equal(sweep.omitted+sweep.details.length,sweep.candidates+sweep.excluded)
assert.equal(sweep.details.length,100)
for(const policy of sweep.policies) {
  const copy = structuredClone(rows)
  let cost = 0n, remain = 0, count = 0
  deltas.forEach((ns,i)=>{
    if(ns<=0n) return
    if(ns>BigInt(policy.budget_ms)*1000000n) { remain++; return }
    copy[i].turns[1].timestamp = instant(ns)
    cost+=(ns+999999n)/1000000n
    count++
  })
  const reference = JSON.parse(audit_publishable(jsonl(copy)))
  assert.equal(policy.late_edges,remain)
  assert.equal(policy.shifted_answers,count)
  assert.equal(BigInt(policy.wait_upper_ms),cost)
  const cap = BigInt(policy.budget_ms)
  const modeled = deltas.filter(n=>n>0n && n<=60000000000n).map(n=>(n+999999n)/1000000n)
  const timeouts = cap===0n ? 0 : modeled.filter(n=>n>cap).length
  assert.equal(policy.timed_out_candidates,timeouts)
  assert.equal(BigInt(policy.timeout_cost_ms),BigInt(timeouts)*cap)
  assert.equal(BigInt(policy.modeled_total_ms),modeled.reduce((s,d)=>s+(d>cap?cap:d),0n))
  assert.equal(policy.p0,reference.p0_count)
  assert.equal(policy.verified,reference.provenance.verified_citations)
  assert.equal(policy.verdict,reference.verdict)
}
assert.deepEqual(replay(jsonl([...rows].reverse())).policies,sweep.policies)
const mixed=JSON.parse(example(8000,'email'))
const plan=replay(JSON.stringify(mixed))
assert.equal(plan.policies[3].late_edges,0)
assert.equal(plan.policies[3].verdict,'HOLD')
const many=JSON.parse(example(8000))
many.turns[1].tool_calls[0].delivered_at=instant(50000000n)
const p=replay(JSON.stringify(many))
assert.equal(p.details[0].critical_call,2)
assert.equal(p.policies[2].shifted_answers,0)
assert.equal(p.policies[3].verified,2)
assert.equal(p.policies[3].verdict,'GO')
for (const [why,mutate] of [
 ['unsupported',r=>delete r.turns[1].tool_calls[1].delivered_at],
 ['unsupported',r=>r.turns[1].citations[1].call_ids=['unknown']],
 ['unsupported',r=>r.turns[1].tool_calls[0].status='failed'],
 ['unsupported',r=>r.turns[1].tool_calls[1].delivered_at=instant(-3000000000n)],
 ['unsupported',r=>r.turns[1].tool_calls[1].retry_of='stock'],
 ['next_turn',r=>r.turns.push({...r.turns[0],turn_index:3,timestamp:instant(2000000000n)})],
 ['over_limit',r=>r.turns[1].tool_calls[1].delivered_at=instant(60000000001n)]
]) {
 const r=JSON.parse(example(8000))
 mutate(r)
 const a=replay(JSON.stringify(r))
 assert.equal(a.details[0].reason,why)
 assert(a.policies.every(policy=>policy.shifted_answers===0))
}
const duplicate=replay(example(8000)+'\n'+example(8000))
assert.equal(duplicate.candidates,0)
for(const input of ['', '{"id":"private_marker"}', '{"id":"shadow",'+example(8000).slice(1),
 ' '.repeat(2097153), (example(8000)+'\n').repeat(1001)]) {
  assert.equal(replay_wait(input),'')
  assert.throws(()=>wasm.replay(input))
}
console.log('Wait replay: JS/WasmGC OK;',deltas.length,'answers x',caps.length,'caps; boundaries and controls OK')

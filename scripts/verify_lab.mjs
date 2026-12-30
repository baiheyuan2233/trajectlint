import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {createAudit,example} from './lab/engine.mjs'
import {audit_publishable} from '../_build/js/release/build/cmd/bridge/bridge.js'

const html = readFileSync('_build/lab/TrajectLint.html','utf8')
const script = html.match(/<script>([\s\S]+)<\/script>/)[1]
assert(html.includes("'sha256-"+createHash('sha256').update(script).digest('base64')+"'"))
assert(html.includes("connect-src 'none'"))
const wasm = Buffer.from(script.match(/atob\('([A-Za-z0-9+/=]+)'\)/)[1],'base64')
assert.deepEqual(wasm,readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm'))
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)),[])
const engine = createAudit(wasm)
const blob = s => new Blob([s])
let cases = 0
for (const variant of ['timing','email','missing']) {
  for (const delivery of [3500,5000,5999,6000,6001,8000,10000]) {
    const text = example(delivery,variant)
    const strict = engine.strict(text)
    const base = engine.base(text)
    assert.equal(base.verdict,variant === 'email' ? 'HOLD' : 'GO')
    assert.equal(strict.verdict,variant === 'timing' && delivery <= 6000 ? 'GO' : 'HOLD')
    assert.equal(strict.provenance.verified_citations,variant !== 'missing' && delivery <= 6000 ? 2 : 1)
    assert.deepEqual(strict, JSON.parse(audit_publishable(text)))
    assert(!JSON.stringify(strict).includes('sample@trace.invalid'))
    cases++
  }
}
assert.equal(engine.strict(example(6000,'timing',true)).verdict,'HOLD')
const good = example(5500).replace('有货，','有货📚，')
const stream = '\uFEFF' + good + '\r\n' + example(8000).replaceAll('stock','goods').replaceAll('price','cost')
for (const width of [1,2,7,4096]) {
  const actual = await engine.read(blob(stream),undefined,width)
  const ref = engine.strict(stream)
  for (const k of ['verdict','provenance','p0_count','total_calls','rule_counts','findings']) assert.deepEqual(actual[k],ref[k])
}
for (const invalid of ['',new Uint8Array([0xff]),good+'\n{',good.replace('"id":','"id":"other","id":'),'x'.repeat(262145)]) {
  await assert.rejects(engine.read(blob(invalid)))
}
await assert.rejects(engine.read(blob(good),()=>{throw Error('cancel')}))
assert.equal((await engine.read(blob(good))).verdict,'GO')
console.log(JSON.stringify({ok:true,cases,stream_widths:4,invalid:5,recovery:true}))

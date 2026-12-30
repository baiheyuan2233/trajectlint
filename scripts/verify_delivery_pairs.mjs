// Independent, deterministic timing oracle for one answered question and two
// asynchronous calls. Each pair differs only in the price's delivered_at field.
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {createHash} from 'node:crypto'
import {example,createAudit} from './lab/engine.mjs'
import * as js from '../_build/js/release/build/cmd/bridge/bridge.js'
const wasm = createAudit(readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm'))
const times = [0,1,999,1000,500000,999999,999999999]
const hash = createHash('sha256')
const errors = []
let pairs = 0, held = 0, passed = 0, baseHeld = 0
const offset = 60_000_000_000n
function timestamp(ns, zone) {
  const local = ns + BigInt(zone)*offset
  return new Date(Number(local/1000000n)).toISOString().slice(0,19)+'.'+String(local%1000000000n).padStart(9,'0')+
    (zone === 0 ? 'Z' : zone > 0 ? '+05:30' : '-07:00')
}
function stream(text,two) {
  const h=two?js.b2_begin_publishable():js.stream_begin_publishable()
  if (two) {
    assert.equal(js.b2_feed_pass1(h,text),'')
    assert.equal(js.b2_begin_pass2(h),'')
  }
  const feed=two?js.b2_feed_pass2:js.stream_feed
  assert.equal(feed(h,text.slice(0,111)),'')
  assert.equal(feed(h,text.slice(111)),'')
  return JSON.parse((two?js.b2_finish:js.stream_finish)(h))
}
for (const part of times) for (const step of [1,10,1000,1000000]) for (const zone of [0,330,-420]) {
  const answer=BigInt(Date.UTC(2026,11,1,0,0,6))*1000000n+BigInt(part)
  const row=JSON.parse(example(6000))
  const turn=row.turns[1]
  turn.timestamp=timestamp(answer,0)
  if (pairs%2) turn.citations.reverse()
  for (const late of [false,true]) {
    const delivery=answer+BigInt(late?step:(pairs%3 ? -step : 0))
    turn.tool_calls[1].delivered_at=timestamp(delivery,zone)
    const text=JSON.stringify(row)
    hash.update(text+'\n')
    if (JSON.parse(js.audit(text)).verdict==='HOLD') baseHeld++
    const actual=JSON.parse(js.audit_publishable(text))
    const future=delivery>answer
    const expected=future?'HOLD':'GO'
    for (const report of [wasm.strict(text),stream(text,false),stream(text,true)]) {
      for(const k of ['verdict','rule_counts','provenance','findings']) assert.deepEqual(report[k],actual[k])
    }
    if(actual.verdict!==expected || actual.provenance.failed_citations!==Number(future) ||
      actual.provenance.verified_citations!==2-Number(future) ||
      (actual.rule_counts['R08-FUTURE-EVIDENCE']??0)!==Number(future)) {
      errors.push({part,step,zone,late,actual:actual.verdict})
    }
    if(future&&actual.verdict==='HOLD')held++
    if(!future&&actual.verdict==='GO')passed++
  }
  pairs++
}
console.log(JSON.stringify({pairs,fixture_sha256:hash.digest('hex'),baseHeld,lateHeld:held,onTimePassed:passed,errors:errors.length,first:errors[0]}))
assert.equal(errors.length,0)

import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {complexExample, createAudit, example} from './lab/engine.mjs'
import {compare_policies, diagnose_causal, minimize_fault} from '../_build/js/release/build/cmd/bridge/bridge.js'

const html = readFileSync('_build/lab/TrajectLint.html', 'utf8')
const script = html.match(/<script>([\s\S]+)<\/script>/)[1]
assert(html.includes("'sha256-" + createHash('sha256').update(script).digest('base64') + "'"), 'CSP hash mismatch')
assert(html.includes("connect-src 'none'"), 'offline CSP missing')
for (const tab of ['Overview', 'Timeline', 'Causal Graph', 'Minimal Reproducer', 'Policy Lab']) {
  assert(html.includes('>' + tab + '</button>'), `missing tab: ${tab}`)
}

const wasm = Buffer.from(script.match(/atob\('([A-Za-z0-9+/=]+)'\)/)[1], 'base64')
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)), [], 'WasmGC must have zero host imports')
const engine = createAudit(wasm)

// 1. Parity on order example + complex retry-timeout example
for (const text of [example(8000), complexExample(120)]) {
  const diag = engine.diagnose(text)
  const mini = engine.minimize(text, 'R08-FUTURE-EVIDENCE', 1337)
  const pol = engine.comparePolicies(text)
  assert.deepEqual(diag, JSON.parse(diagnose_causal(text)))
  assert.deepEqual(mini, JSON.parse(minimize_fault(text, 'R08-FUTURE-EVIDENCE', 1337)))
  assert.deepEqual(pol, JSON.parse(compare_policies(text)))
  for (const out of [diag, mini, pol]) {
    const raw = JSON.stringify(out)
    assert(!/complex_order_demo|price_try1|price_try2|shop\.invalid|aux\.invalid|sample@trace\.invalid/.test(raw), 'raw marker leaked')
  }
}

// 2. Embedded WasmGC minimizer on 1,003-call stress example
const stress = complexExample(1000)
const t0 = performance.now()
const stressMin = engine.minimize(stress, 'R08-FUTURE-EVIDENCE', 1337)
const ms = Math.round(performance.now() - t0)
assert.equal(stressMin.original_calls, 1003)
assert.equal(stressMin.minimized_calls, 2)
assert(stressMin.call_reduction_bps >= 9900)
assert.equal(stressMin.target_preserved, true)
assert.equal(stressMin.is_global_minimum_proven, false)

console.log(JSON.stringify({
  ok: true,
  tabs: 5,
  csp_offline: true,
  wasm_imports: 0,
  wasm_js_parity: true,
  stress_1003_minimized_calls: stressMin.minimized_calls,
  stress_1003_reduction_pct: +(stressMin.call_reduction_bps / 100).toFixed(2),
  stress_1003_wasm_ms: ms,
}))

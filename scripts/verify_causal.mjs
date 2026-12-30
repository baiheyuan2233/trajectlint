import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {diagnose_causal} from '../_build/js/release/build/cmd/bridge/bridge.js'

const iso = ms => new Date(Date.UTC(2026, 11, 1) + ms).toISOString()

function makeComplex(noiseCalls = 0) {
  const calls = [
    {
      call_id: 'stock_1',
      tool_name: 'stock_lookup',
      url: 'https://shop.invalid/stock',
      status: 'success',
      started_at: iso(500),
      finished_at: iso(2000),
      execution_mode: 'async',
      delivered_at: iso(2500),
      parallel_group: 'g_order',
      http_status: 200,
      content: 'Synthetic inventory record confirming twelve units available in warehouse A.',
    },
    {
      call_id: 'price_try1',
      tool_name: 'price_lookup',
      url: 'https://shop.invalid/price',
      status: 'failed',
      started_at: iso(1000),
      finished_at: iso(3000),
      execution_mode: 'async',
      delivered_at: iso(3200),
      parallel_group: 'g_order',
      http_status: 504,
      error_snippet: 'gateway timeout',
    },
    {
      call_id: 'price_try2',
      tool_name: 'price_lookup',
      url: 'https://shop.invalid/price',
      status: 'success',
      started_at: iso(3500),
      finished_at: iso(5000),
      execution_mode: 'async',
      delivered_at: iso(8000),
      retry_of: 'price_try1',
      http_status: 200,
      content: 'Synthetic price record confirming retail price eighty-nine effective today.',
    },
  ]
  const refIds = ['stock_1', 'price_try1', 'price_try2']
  for (let i = 0; i < noiseCalls; i++) {
    const id = `noise_${i}`
    calls.push({
      call_id: id,
      tool_name: 'aux_lookup',
      url: `https://aux.invalid/item/${i}`,
      status: 'success',
      started_at: iso(100 + (i % 1000)),
      finished_at: iso(150 + (i % 1000)),
      execution_mode: 'async',
      delivered_at: iso(200 + (i % 1000)),
      http_status: 200,
      content: `Synthetic unrelated background lookup payload number ${i} exceeding minimum byte threshold.`,
    })
    refIds.push(id)
  }
  return JSON.stringify({
    id: 'complex_diag',
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: refIds,
    turns: [
      {turn_index: 1, role: 'user', timestamp: iso(0), content: 'check order details'},
      {
        turn_index: 2,
        role: 'assistant',
        timestamp: iso(6000),
        content: 'in stock, price 89',
        citations: [
          {claim_id: 'stock_ok', call_ids: ['stock_1'], role: 'supporting'},
          {claim_id: 'price_val', call_ids: ['price_try2'], role: 'supporting'},
        ],
        tool_calls: calls,
      },
    ],
  })
}

// 1. JS bridge diagnosis
const input = makeComplex(20)
const jsRaw = diagnose_causal(input)
assert(jsRaw.length > 0, 'diagnose_causal returned empty string')
assert(!/complex_diag|price_try1|price_try2|shop\.invalid|aux\.invalid/.test(jsRaw), 'raw identifiers leaked')
const jsRep = JSON.parse(jsRaw)
assert.equal(jsRep.verdict, 'HOLD')
assert(jsRep.total_provable_violations >= 1)
assert(jsRep.total_candidate_root_causes >= 1)
assert.equal(jsRep.trajectories[0].is_dag, true)
assert.equal(jsRep.trajectories[0].cycle_count, 0)

// 2. WasmGC parity (zero imports check)
const wasm = readFileSync('_build/wasm-gc/release/build/cmd/bridge/bridge.wasm')
assert.deepEqual(WebAssembly.Module.imports(new WebAssembly.Module(wasm)), [])
const api = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports
function encode(text) {
  const buf = api.text_begin()
  for (const ch of text) api.text_push(buf, ch.codePointAt(0))
  return api.text_end(buf)
}
function decode(ref) {
  let out = ''
  for (let i = 0, n = api.text_length(ref); i < n; i++) out += String.fromCharCode(api.text_unit(ref, i))
  return out
}
const wasmRaw = decode(api.diagnose_causal(encode(input)))
assert.deepEqual(JSON.parse(wasmRaw), jsRep, 'WasmGC vs JS diagnose_causal mismatch')

// 3. CLI --diagnose check
const dir = mkdtempSync(join(tmpdir(), 'tl-diag-'))
try {
  const f = join(dir, 'complex.jsonl')
  writeFileSync(f, input + '\n', 'utf8')
  const res = spawnSync(process.execPath, ['cli.mjs', '--diagnose', f], {encoding: 'utf8'})
  assert.equal(res.status, 1, `expected exit 1, got ${res.status}: ${res.stderr}`)
  assert.deepEqual(JSON.parse(res.stdout), jsRep)
} finally {
  rmSync(dir, {recursive: true, force: true})
}

// 4. Linear scaling sanity check (1k and 5k calls)
const scaling = {}
for (const n of [1000, 5000]) {
  const payload = makeComplex(n)
  const t0 = performance.now()
  const rep = JSON.parse(diagnose_causal(payload))
  const ms = Math.round(performance.now() - t0)
  assert.equal(rep.verdict, 'HOLD')
  assert.equal(rep.trajectories[0].truncated_graph, true)
  scaling[n] = {ms, nodes: rep.trajectories[0].node_count, edges: rep.trajectories[0].edge_count}
}

console.log(JSON.stringify({ok: true, wasm_js_parity: true, cli_exit: 1, zero_echo: true, scaling}))

import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {audit_publishable, minimize_fault} from '../_build/js/release/build/cmd/bridge/bridge.js'

const iso = ms => new Date(Date.UTC(2026, 11, 1) + ms).toISOString()

function makeNoisy(noiseCalls, includePii = false) {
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
      http_status: 200,
      content: 'Synthetic inventory payload confirming twelve units available in warehouse A.',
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
      content: 'Synthetic price payload confirming retail price eighty-nine effective today.',
    },
  ]
  const refs = ['stock_1', 'price_try1', 'price_try2']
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
      content: `Synthetic unrelated background payload number ${i} exceeding sixty-four UTF-8 bytes.`,
    })
    refs.push(id)
  }
  const userContent = includePii
    ? 'check order status and notify alice.secret@corp.invalid'
    : 'check order status'
  return JSON.stringify({
    id: 'min_bench',
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: refs,
    turns: [
      {turn_index: 1, role: 'user', timestamp: iso(0), content: userContent},
      {
        turn_index: 2,
        role: 'assistant',
        timestamp: iso(6000),
        content: 'in stock and price 89',
        citations: [
          {claim_id: 'in_stock', call_ids: ['stock_1'], role: 'supporting'},
          {claim_id: 'sale_price', call_ids: ['price_try2'], role: 'supporting'},
        ],
        tool_calls: calls,
      },
    ],
  })
}

const results = {}
for (const n of [1000, 10000]) {
  const input = makeNoisy(n, false)
  const t0 = performance.now()
  const raw = minimize_fault(input, 'R08-FUTURE-EVIDENCE', 1337)
  const ms = Math.round(performance.now() - t0)
  assert(raw.length > 0)
  assert(!/min_bench|price_try|shop\.invalid|aux\.invalid/.test(raw), 'raw identifiers leaked')
  const r = JSON.parse(raw)
  assert.equal(r.target_preserved, true)
  assert.equal(r.logical_binding_preserved, true)
  assert.equal(r.strict_schema_valid, true)
  assert.equal(r.no_new_synthetic_errors, true)
  assert.equal(r.is_global_minimum_proven, false)
  assert.equal(r.minimized_calls, 2)
  assert.equal(r.minimized_turns, 2)
  assert(r.call_reduction_bps >= 9500, `expected >=95% reduction, got ${r.call_reduction_bps} bps`)
  results[n] = {
    original_calls: r.original_calls,
    minimized_calls: r.minimized_calls,
    call_reduction_pct: +(r.call_reduction_bps / 100).toFixed(2),
    byte_reduction_pct: +(r.byte_reduction_bps / 100).toFixed(2),
    reaudit_count: r.reaudit_count,
    cache_hits: r.cache_hits,
    runtime_ms: ms,
    optimality_class: r.optimality_class,
  }
}

// WasmGC parity check on 100-call noisy log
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
const sample = makeNoisy(100, false)
const jsOut = JSON.parse(minimize_fault(sample, 'R08-FUTURE-EVIDENCE', 1337))
const wasmOut = JSON.parse(decode(api.minimize_fault(encode(sample), encode('R08-FUTURE-EVIDENCE'), 1337)))
assert.deepEqual(wasmOut, jsOut, 'WasmGC vs JS minimize_fault mismatch')

// CLI default (no disk write) + --write-repro (redacted & re-audited)
const dir = mkdtempSync(join(tmpdir(), 'tl-min-'))
try {
  const piiFile = join(dir, 'noisy_pii.jsonl')
  const reproFile = join(dir, 'repro.jsonl')
  const blockedFile = join(dir, 'blocked_r06.jsonl')
  writeFileSync(piiFile, makeNoisy(120, true) + '\n', 'utf8')

  const dry = spawnSync(process.execPath, ['cli.mjs', '--minimize', '--target-rule', 'R08-FUTURE-EVIDENCE', piiFile], {encoding: 'utf8'})
  assert.equal(dry.status, 1)
  const dryJson = JSON.parse(dry.stdout)
  assert.equal(dryJson.written, false)
  assert(!dry.stdout.includes('alice.secret@corp.invalid'))

  const wr = spawnSync(process.execPath, ['cli.mjs', '--minimize', '--target-rule', 'R08-FUTURE-EVIDENCE', '--write-repro', reproFile, piiFile], {encoding: 'utf8'})
  assert.equal(wr.status, 1)
  const wrJson = JSON.parse(wr.stdout)
  assert.equal(wrJson.written, true)
  assert(existsSync(reproFile))
  const saved = readFileSync(reproFile, 'utf8')
  assert(!saved.includes('alice.secret@corp.invalid'), 'PII leaked into reproducer file')
  assert(saved.includes('price_try1') && saved.includes('price_try2'), 'retry dependency chain must be preserved')
  assert(!saved.includes('noise_'), 'unrelated noise calls must be dropped')
  const reaudit = JSON.parse(audit_publishable(saved))
  assert.equal(reaudit.verdict, 'HOLD')
  assert(reaudit.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'))
  assert(!reaudit.findings.some(f => f.rule_id.startsWith('R06-')))

  const blk = spawnSync(process.execPath, ['cli.mjs', '--minimize', '--target-rule', 'R06-PII-EMAIL', '--write-repro', blockedFile, piiFile], {encoding: 'utf8'})
  assert.equal(blk.status, 1)
  assert(!existsSync(blockedFile), 'R06 privacy reproducer must never be written')
} finally {
  rmSync(dir, {recursive: true, force: true})
}

console.log(JSON.stringify({ok: true, wasm_js_parity: true, cli_redacted_repro: true, results}))

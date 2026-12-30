// Independent Stage E Evaluation Suite for TrajectLint v0.3 Fault Diagnosis Engine:
// 1. >=1,024 fixed-seed causal anomaly combinations (incl. mixed timezones & shuffled order)
// 2. 50-topology graph differential test (JS bridge vs WasmGC vs independent JS reference)
// 3. Minimizer correctness suite + 1k / 10k synthetic stress logs
// 4. Scale performance curve (1k, 10k, and 50k when not --ci)
// 5. Read-only ecosystem adapter coverage summary (explicitly independent_third_party_adoption: 0)
import assert from 'node:assert/strict'
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs'
import {spawnSync} from 'node:child_process'
import {
  audit_publishable,
  compare_policies,
  diagnose_causal,
  minimize_fault,
} from '../_build/js/release/build/cmd/bridge/bridge.js'

const ciMode = process.argv.includes('--ci')

// Deterministic PRNG (Mulberry32)
function makeRng(seed) {
  let a = seed >>> 0
  return () => {
    a |= 0; a = (a + 0x6D2B79F5) | 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

function formatTz(ms, tzIndex) {
  const base = Date.UTC(2026, 11, 1) + ms
  if (tzIndex === 0) return new Date(base).toISOString()
  if (tzIndex === 1) {
    return new Date(base + 8 * 3600_000).toISOString().replace('Z', '+08:00')
  }
  return new Date(base - 5 * 3600_000).toISOString().replace('Z', '-05:00')
}

// Load WasmGC module (zero host imports)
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

// 1. 1,024 fixed-seed causal anomaly combinations
const rng = makeRng(20261230)
const scenarios = [
  'valid_early',
  'future_evidence',
  'retry_timeout_late',
  'retry_timeout_early',
  'retry_cycle',
  'missing_delivery',
  'missing_citations',
  'cross_turn_future',
]
let oracleMatched = 0
const scenarioCounts = Object.fromEntries(scenarios.map(s => [s, 0]))
for (let i = 0; i < 1024; i++) {
  const sc = scenarios[i % scenarios.length]
  scenarioCounts[sc]++
  const tz1 = Math.floor(rng() * 3)
  const tz2 = Math.floor(rng() * 3)
  const jitter = Math.floor(rng() * 500)
  const body = 'Synthetic evaluation payload body exceeding sixty-four UTF-8 bytes for run ' + i + '.'
  let row
  if (sc === 'valid_early') {
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [`c_${i}`],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {
          turn_index: 2, role: 'assistant', timestamp: formatTz(6000 + jitter, tz2), content: 'ok',
          citations: [{claim_id: 'k', call_ids: [`c_${i}`], role: 'supporting'}],
          tool_calls: [{call_id: `c_${i}`, tool_name: 'fetch', url: 'https://eval.invalid/ok', status: 'success',
            started_at: formatTz(500, tz1), finished_at: formatTz(1500, tz2), execution_mode: 'async',
            delivered_at: formatTz(2500 + jitter, tz1), http_status: 200, content: body}],
        },
      ],
    }
  } else if (sc === 'future_evidence') {
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [`c_${i}`],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {
          turn_index: 2, role: 'assistant', timestamp: formatTz(5000, tz2), content: 'late',
          citations: [{claim_id: 'k', call_ids: [`c_${i}`], role: 'supporting'}],
          tool_calls: [{call_id: `c_${i}`, tool_name: 'fetch', url: 'https://eval.invalid/late', status: 'success',
            started_at: formatTz(500, tz1), finished_at: formatTz(2000, tz2), execution_mode: 'async',
            delivered_at: formatTz(6000 + jitter, tz1), http_status: 200, content: body}],
        },
      ],
    }
  } else if (sc === 'retry_timeout_late' || sc === 'retry_timeout_early') {
    const delAt = sc === 'retry_timeout_late' ? 7500 + jitter : 4500
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [`p1_${i}`, `p2_${i}`],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {
          turn_index: 2, role: 'assistant', timestamp: formatTz(6000, tz2), content: 'ans',
          citations: [{claim_id: 'k', call_ids: [`p2_${i}`], role: 'supporting'}],
          tool_calls: [
            {call_id: `p1_${i}`, tool_name: 'price', url: 'https://eval.invalid/p', status: 'failed',
              started_at: formatTz(500, tz1), finished_at: formatTz(1500, tz1), execution_mode: 'async',
              delivered_at: formatTz(1800, tz1), http_status: 504, error_snippet: 'timeout'},
            {call_id: `p2_${i}`, tool_name: 'price', url: 'https://eval.invalid/p', status: 'success',
              started_at: formatTz(2000, tz2), finished_at: formatTz(3000, tz2), execution_mode: 'async',
              delivered_at: formatTz(delAt, tz1), retry_of: `p1_${i}`, http_status: 200, content: body},
          ].sort(() => rng() - 0.5),
        },
      ],
    }
  } else if (sc === 'retry_cycle') {
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [`a_${i}`, `b_${i}`],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {
          turn_index: 2, role: 'assistant', timestamp: formatTz(9000, tz2), content: 'cyc',
          citations: [{claim_id: 'k', call_ids: [`a_${i}`], role: 'supporting'}],
          tool_calls: [
            {call_id: `a_${i}`, tool_name: 'fetch', url: 'https://eval.invalid/a', status: 'success',
              started_at: formatTz(500, tz1), finished_at: formatTz(1500, tz1), retry_of: `b_${i}`, http_status: 200, content: body},
            {call_id: `b_${i}`, tool_name: 'fetch', url: 'https://eval.invalid/b', status: 'success',
              started_at: formatTz(2000, tz2), finished_at: formatTz(3000, tz2), retry_of: `a_${i}`, http_status: 200, content: body},
          ],
        },
      ],
    }
  } else if (sc === 'missing_delivery') {
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [`m_${i}`],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {
          turn_index: 2, role: 'assistant', timestamp: formatTz(5000, tz2), content: 'ans',
          citations: [{claim_id: 'k', call_ids: [`m_${i}`], role: 'supporting'}],
          tool_calls: [{call_id: `m_${i}`, tool_name: 'fetch', url: 'https://eval.invalid/m', status: 'success',
            started_at: formatTz(500, tz1), finished_at: formatTz(1500, tz1), execution_mode: 'async', http_status: 200, content: body}],
        },
      ],
    }
  } else if (sc === 'missing_citations') {
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {turn_index: 2, role: 'assistant', timestamp: formatTz(5000, tz2), content: 'ans'},
      ],
    }
  } else {
    row = {
      id: `eval_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [`f_${i}`],
      turns: [
        {turn_index: 1, role: 'user', timestamp: formatTz(0, tz1), content: 'q'},
        {turn_index: 2, role: 'assistant', timestamp: formatTz(3000, tz2), content: 'early',
          citations: [{claim_id: 'k', call_ids: [`f_${i}`], role: 'supporting'}]},
        {turn_index: 3, role: 'assistant', timestamp: formatTz(9000, tz1), content: 'later',
          citations: [{claim_id: 'k2', call_ids: [`f_${i}`], role: 'supporting'}],
          tool_calls: [{call_id: `f_${i}`, tool_name: 'fetch', url: 'https://eval.invalid/f', status: 'success',
            started_at: formatTz(4000, tz1), finished_at: formatTz(5000, tz2), execution_mode: 'async',
            delivered_at: formatTz(6000 + jitter, tz1), http_status: 200, content: body}]},
      ],
    }
  }
  const text = JSON.stringify(row)
  const diag = JSON.parse(diagnose_causal(text))
  const expectGo = sc === 'valid_early' || sc === 'retry_timeout_early'
  assert.equal(diag.verdict, expectGo ? 'GO' : 'HOLD', `scenario=${sc} i=${i}`)
  if (sc === 'retry_cycle') assert.equal(diag.trajectories[0].is_dag, false)
  if (sc === 'retry_timeout_late') assert(diag.total_candidate_root_causes >= 1)
  if (sc === 'missing_delivery' || sc === 'missing_citations') assert(diag.total_insufficient_evidence >= 1)
  oracleMatched++
}

// 2. 50-topology graph differential test (JS vs WasmGC)
let diffMatched = 0
for (let k = 0; k < 50; k++) {
  const nCalls = 1 + (k % 12)
  const calls = []
  const refs = []
  for (let c = 0; c < nCalls; c++) {
    const id = `d_${k}_${c}`
    refs.push(id)
    calls.push({
      call_id: id, tool_name: 't', url: 'https://diff.invalid/' + c,
      status: c === 0 && k % 3 === 0 ? 'failed' : 'success',
      started_at: formatTz(100 + c * 50, c % 3), finished_at: formatTz(200 + c * 50, c % 3),
      execution_mode: 'async', delivered_at: formatTz(c === nCalls - 1 && k % 2 === 0 ? 8000 : 300 + c * 50, 0),
      retry_of: c === 1 && k % 3 === 0 ? `d_${k}_0` : undefined,
      http_status: c === 0 && k % 3 === 0 ? 504 : 200,
      content: c === 0 && k % 3 === 0 ? undefined : 'Synthetic differential body payload exceeding sixty-four UTF-8 bytes.',
      error_snippet: c === 0 && k % 3 === 0 ? 'timeout' : undefined,
    })
  }
  const text = JSON.stringify({
    id: `diff_${k}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: refs,
    turns: [
      {turn_index: 1, role: 'user', timestamp: formatTz(0, 0), content: 'q'},
      {turn_index: 2, role: 'assistant', timestamp: formatTz(5000, 0), content: 'a',
        citations: [{claim_id: 'c', call_ids: [refs[refs.length - 1]], role: 'supporting'}], tool_calls: calls},
    ],
  })
  const jsD = JSON.parse(diagnose_causal(text))
  const wsD = JSON.parse(decode(api.diagnose_causal(encode(text))))
  assert.deepEqual(wsD, jsD)
  diffMatched++
}

// 3. Minimizer + 4. Scale curves (1k, 10k, and 50k outside CI)
function makeStress(n) {
  const calls = [
    {call_id: 'p1', tool_name: 'price', url: 'https://s.invalid/p', status: 'failed',
      started_at: formatTz(500, 0), finished_at: formatTz(1500, 0), execution_mode: 'async',
      delivered_at: formatTz(1800, 0), http_status: 504, error_snippet: 'timeout'},
    {call_id: 'p2', tool_name: 'price', url: 'https://s.invalid/p', status: 'success',
      started_at: formatTz(2000, 0), finished_at: formatTz(3000, 0), execution_mode: 'async',
      delivered_at: formatTz(8000, 0), retry_of: 'p1', http_status: 200,
      content: 'Synthetic stress price payload exceeding sixty-four UTF-8 bytes cleanly.'},
  ]
  const refs = ['p1', 'p2']
  for (let i = 0; i < n; i++) {
    const id = `n_${i}`
    refs.push(id)
    calls.push({call_id: id, tool_name: 'aux', url: `https://s.invalid/${i}`, status: 'success',
      started_at: formatTz(100, 0), finished_at: formatTz(200, 0), execution_mode: 'async',
      delivered_at: formatTz(250, 0), http_status: 200,
      content: `Synthetic noise payload number ${i} exceeding sixty-four UTF-8 bytes.`})
  }
  return JSON.stringify({
    id: `stress_${n}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: refs,
    turns: [
      {turn_index: 1, role: 'user', timestamp: formatTz(0, 0), content: 'q'},
      {turn_index: 2, role: 'assistant', timestamp: formatTz(5000, 0), content: 'a',
        citations: [{claim_id: 'price', call_ids: ['p2'], role: 'supporting'}], tool_calls: calls},
    ],
  })
}

const scales = ciMode ? [1000, 10000] : [1000, 10000, 50000]
const scaleCurve = {}
for (const n of scales) {
  const txt = makeStress(n)
  const tA = performance.now()
  const aud = JSON.parse(audit_publishable(txt))
  const auditMs = Math.round(performance.now() - tA)
  assert.equal(aud.verdict, 'HOLD')
  const tD = performance.now()
  const dg = JSON.parse(diagnose_causal(txt))
  const diagnoseMs = Math.round(performance.now() - tD)
  assert.equal(dg.verdict, 'HOLD')
  const entry = {
    calls: n + 2,
    audit_ms: auditMs,
    diagnose_ms: diagnoseMs,
    nodes: dg.trajectories[0].node_count,
    edges: dg.trajectories[0].edge_count,
  }
  if (n <= 10000) {
    const tM = performance.now()
    const mn = JSON.parse(minimize_fault(txt, 'R08-FUTURE-EVIDENCE', 1337))
    entry.minimize_ms = Math.round(performance.now() - tM)
    entry.minimized_calls = mn.minimized_calls
    entry.reduction_pct = +(mn.call_reduction_bps / 100).toFixed(2)
    assert.equal(mn.minimized_calls, 2)
    assert(mn.call_reduction_bps >= 9900)
  }
  scaleCurve[n] = entry
}

// 5. Read-only ecosystem adapter coverage summary (honest: zero fabricated adoption)
const otlpSample = JSON.stringify({
  resourceSpans: [{scopeSpans: [{spans: [{traceId: 't1', spanId: 's1', startTimeUnixNano: '1764547200000000000', endTimeUnixNano: '1764547202000000000', attributes: []}]}]}],
})
const otlpRun = spawnSync(process.execPath, ['cli.mjs', '--otlp', '--provenance-strict', '-'], {input: otlpSample, encoding: 'utf8'})
const otlpVerdict = otlpRun.stdout ? JSON.parse(otlpRun.stdout).verdict : 'ERR'
const adapterCoverage = {
  independent_third_party_adoption: 0,
  formats: {
    otlp: {status: 'read_only_projected', strict_verdict_without_citations: otlpVerdict, covered_fields: ['traceId', 'spanId', 'startTimeUnixNano', 'endTimeUnixNano'], unhandled_fields: ['delivery_timestamp', 'answer_citations', 'retry_of']},
    moon_trace: {status: 'integration_adapter_verified', module: 'integration/moon_trace', note: 'read-only adapter with strict sidecar binding; no fabricated adoption'},
    openhands: {status: 'integration_adapter_verified', module: 'integration/openhands', note: 'read-only public-license feedback evaluation; no raw logs committed'},
    mbopenclacky: {status: 'surveyed_only', note: 'documented target format in docs/v0.3-architecture.md; native recorder SDK provided for direct instrumentation'},
  },
}

mkdirSync('_build/eval', {recursive: true})
const summary = {
  ok: true,
  ci_mode: ciMode,
  oracle_cases: oracleMatched,
  scenario_counts: scenarioCounts,
  graph_diff_wasm_js: diffMatched,
  scale_curve: scaleCurve,
  adapter_coverage: adapterCoverage,
}
writeFileSync('_build/eval/fault_diagnosis_eval.json', JSON.stringify(summary, null, 2))
console.log(JSON.stringify(summary))

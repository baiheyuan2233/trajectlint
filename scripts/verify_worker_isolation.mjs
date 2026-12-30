import {existsSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {isDeepStrictEqual as same} from 'node:util'
import {Worker} from 'node:worker_threads'

// Stage C concurrency isolation verification:
// - Spawns 4 isolated `node:worker_threads` workers coordinated by `SharedArrayBuffer` + `Atomics`
//   barriers (zero sleep). Each worker loads its OWN MoonBit JS release bridge instance and creates
//   independent B1 (`stream_begin_publishable`) and B2 (`b2_begin_publishable`) sessions.
// - Runs 20 barrier-synchronized rounds interleaving: clean GO, future-evidence HOLD, body email HOLD,
//   unknown extension ERR, empty call_ids HOLD, async no delivery HOLD, CRLF/BOM, truncated line ERR,
//   abort + post-abort finish rejection, double-finish rejection, and recovery on fresh session.
// - Compares every completed session against the Full reference (`audit_publishable`), checks
//   pre-truncation `rule_counts`, and asserts ZERO raw sentinel echo.
// - Explicitly does NOT claim arbitrary cross-thread shared handle safety.

const isWorker = process.argv[2] === '--worker'
if (isWorker) {
  const {parentPort, workerData} = await import('node:worker_threads')
  const {pathToFileURL} = await import('node:url')
  const {workerId, sab, cleanStr, futureStr, bridgePath, rounds} = workerData
  const ctrl = new Int32Array(sab) // [phaseCounter, arrivedCount, ...]
  const m = await import(pathToFileURL(bridgePath))
  const MAIL = 'worker_marker@trace.invalid'

  const canon = s => {
    if (!s) return null
    const r = JSON.parse(s)
    r.findings = r.findings.map(f => JSON.stringify(f)).sort()
    return r
  }

  let seed = (264919 + workerId * 7919) >>> 0
  const rand = n => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) % n)

  function barrier(targetPhase) {
    const arrived = Atomics.add(ctrl, 1, 1) + 1
    if (arrived === 4) {
      Atomics.store(ctrl, 1, 0)
      Atomics.store(ctrl, 0, targetPhase)
      Atomics.notify(ctrl, 0)
    } else {
      while (Atomics.load(ctrl, 0) < targetPhase) {
        Atomics.wait(ctrl, 0, Atomics.load(ctrl, 0))
      }
    }
  }

  let checks = 0
  let cancelled = 0
  let postAbortRejected = 0
  let doubleFinishRejected = 0
  let echoes = 0
  const errors = []

  for (let round = 0; round < rounds; round++) {
    const cases = []
    for (let i = 0; i < 8; i++) {
      const r = JSON.parse(i === 1 ? futureStr : cleanStr)
      r.id = `w${workerId}_r${round}_${i}`
      r.turns[0].content = `📚 中文 ${workerId}-${i}`
      if (i === 2) r.turns[0].content += ` ${MAIL}`
      if (i === 3) r.extra = 'unknown'
      if (i === 4) r.turns[1].citations[0].call_ids = []
      if (i === 5) r.turns[1].tool_calls[0].execution_mode = 'async'
      const line = JSON.stringify(r)
      const s = (round % 2 === 0 ? '\uFEFF' : '') + line + (i === 6 ? '\n{' : '\r\n')
      const rawRef = m.audit_publishable(s)
      if (rawRef.includes(MAIL)) echoes++
      const ref = canon(rawRef)
      cases.push({
        i, s, ref,
        b1: m.stream_begin_publishable(),
        b2: m.b2_begin_publishable(),
        b1Err: '', b2Err: '', off: 0, aborted: false,
      })
    }

    barrier(round * 3 + 1)
    // Pass 1 (interleaved random chunk sizes)
    while (cases.some(c => c.off < c.s.length)) {
      const start = rand(cases.length)
      for (let j = 0; j < cases.length; j++) {
        const c = cases[(j + start) % cases.length]
        if (c.off >= c.s.length) continue
        const chunk = c.s.slice(c.off, c.off + 1 + rand(48))
        c.off += chunk.length
        if (!c.b1Err && !c.aborted) c.b1Err = m.stream_feed(c.b1, chunk)
        if (!c.b2Err && !c.aborted) c.b2Err = m.b2_feed_pass1(c.b2, chunk)
        if (c.i === 7 && !c.aborted) {
          m.stream_abort(c.b1)
          m.b2_abort(c.b2)
          c.aborted = true
          cancelled++
        }
      }
    }
    for (const c of cases) {
      if (!c.b2Err && !c.aborted) c.b2Err = m.b2_begin_pass2(c.b2)
      c.off = 0
    }

    barrier(round * 3 + 2)
    // Pass 2
    while (cases.some(c => c.off < c.s.length)) {
      for (const c of cases) {
        if (c.off >= c.s.length) continue
        const chunk = c.s.slice(c.off, c.off + 1 + rand(48))
        c.off += chunk.length
        if (!c.b2Err && !c.aborted) c.b2Err = m.b2_feed_pass2(c.b2, chunk)
      }
    }

    barrier(round * 3 + 3)
    for (const c of cases) {
      const out1 = m.stream_finish(c.b1)
      const out2 = m.b2_finish(c.b2)
      if ([out1, out2, c.b1Err, c.b2Err].some(v => v?.includes(MAIL))) echoes++
      if (c.aborted) {
        if (out1 !== '' || out2 !== '') errors.push([round, c.i, 'post_abort_not_empty'])
        else postAbortRejected++
      } else {
        if (!same(canon(out1), c.ref)) errors.push([round, c.i, 'b1_mismatch'])
        if (!same(canon(out2), c.ref)) errors.push([round, c.i, 'b2_mismatch'])
        // Verify double-finish rejected cleanly
        const dup1 = m.stream_finish(c.b1)
        const dup2 = m.b2_finish(c.b2)
        if (dup1 !== '' || dup2 !== '') errors.push([round, c.i, 'double_finish_not_empty'])
        else doubleFinishRejected++
      }
      checks += 2
    }
    // Verify clean recovery on a fresh session after errors/aborts
    const rec = m.stream_begin_publishable()
    const re = m.stream_feed(rec, cleanStr)
    const ro = m.stream_finish(rec)
    if (re !== '' || JSON.parse(ro).verdict !== 'GO') errors.push([round, 'recovery_failed'])
  }

  parentPort.postMessage({workerId, checks, cancelled, postAbortRejected, doubleFinishRejected, echoes, errorCount: errors.length, errors: errors.slice(0, 5)})
  process.exit(0)
}

const assert = (c, m) => { if (!c) { console.error('WORKER_ISOLATION_FAILED:', m); process.exit(1) } }
const bridgePath = resolve('_build/js/release/build/cmd/bridge/bridge.js')
assert(existsSync(bridgePath), `release bridge missing: ${bridgePath}`)

const cleanStr = readFileSync('examples/future_evidence_fixed.jsonl', 'utf8').trim()
const futureStr = readFileSync('examples/future_evidence.jsonl', 'utf8').trim()
const sab = new SharedArrayBuffer(16)
const ROUNDS = 20

const workerResults = await Promise.all([0, 1, 2, 3].map(workerId => new Promise((res, rej) => {
  const w = new Worker(new URL(import.meta.url), {
    argv: ['--worker'],
    workerData: {workerId, sab, cleanStr, futureStr, bridgePath, rounds: ROUNDS},
  })
  w.once('message', res)
  w.once('error', rej)
  w.once('exit', code => { if (code !== 0) rej(new Error(`worker ${workerId} exited ${code}`)) })
})))

const totals = workerResults.reduce((a, r) => ({
  checks: a.checks + r.checks,
  cancelled: a.cancelled + r.cancelled,
  postAbortRejected: a.postAbortRejected + r.postAbortRejected,
  doubleFinishRejected: a.doubleFinishRejected + r.doubleFinishRejected,
  echoes: a.echoes + r.echoes,
  errorCount: a.errorCount + r.errorCount,
}), {checks: 0, cancelled: 0, postAbortRejected: 0, doubleFinishRejected: 0, echoes: 0, errorCount: 0})

assert(totals.errorCount === 0 && totals.echoes === 0 && totals.checks === 4 * ROUNDS * 8 * 2,
  `worker isolation failure: ${JSON.stringify(workerResults)}`)

console.log(JSON.stringify({
  ok: true,
  model: '4_isolated_worker_threads_barrier_sync',
  shared_handle_safety_claimed: false,
  rounds_per_worker: ROUNDS,
  workers: 4,
  ...totals,
}))

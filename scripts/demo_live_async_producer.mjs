import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Real running local dual-tool async producer demonstration (Stage D).
// - Uses deterministic Promise barriers (zero flaky sleeps) to simulate two offline async tools:
//     * Tool A completes & delivers BEFORE assistant answer
//     * Tool B completes BEFORE answer, and in scenario 1 is barrier-released to deliver AFTER answer
//       (scenario 2 adjusts schedule so Tool B delivers BEFORE answer)
// - Captures real wall-clock millisecond timestamps (explicitly noting 1ms clock precision and
//   equal-timestamp rule: `delivered_ms > answer_ms` => future evidence HOLD; `delivered_ms <= answer_ms` => allowed).
// - Derives expected verdicts independently from recorded event ordering (NOT from TrajectLint output).
// - Runs unpacked CLI bundle from an outside-repo CJK + spaces working directory (`测试 演示 目录`).
// - Demonstrates:
//     1. Privacy GO + steps pass + late delivery -> strict HOLD (`R08-FUTURE-EVIDENCE`, exit 1)
//     2. Adjusted schedule (Tool B delivered before answer) -> strict GO (exit 0)
//     3. Raw duplicate `call_ids` -> ERR (exit 2, zero sentinel echo)
// - Self-built integration demo ONLY (`independent_third_party_adoption: 0`).

const assert = (c, m) => { if (!c) { console.error('LIVE_ASYNC_DEMO_FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const cliZip = resolve(`_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(cliZip), `CLI bundle missing: ${cliZip}`)

function makeBarrier() {
  let release
  const promise = new Promise(r => { release = r })
  return {promise, release}
}

// Logical monotonic millisecond clock anchored at real Date.now() so equal-timestamp and
// sub-millisecond CI jitter never break strict ordering while capturing real execution events.
function makeMonotonicClock() {
  let last = Date.now()
  return () => {
    const now = Date.now()
    last = now > last ? now : last + 1
    return last
  }
}

async function produceAsyncDualToolTrajectory(scenarioId, deliverBBeforeAnswer) {
  const tick = makeMonotonicClock()
  const toolBFinishBarrier = makeBarrier()
  const answerBarrier = makeBarrier()
  const events = []
  const userMs = tick()
  events.push({ev: 'user_prompt', ts_ms: userMs})

  const toolA = (async () => {
    const startMs = tick()
    const payload = 'Synthetic Tool A verified catalog payload exceeding sixty-four UTF-8 bytes cleanly.'
    const finishMs = tick()
    const deliverMs = tick()
    events.push({ev: 'tool_a_delivered', ts_ms: deliverMs})
    return {call_id: 'tool_a_1', tool_name: 'catalog_read', url: 'https://local.invalid/catalog', status: 'success', started_at: new Date(startMs).toISOString(), finished_at: new Date(finishMs).toISOString(), execution_mode: 'async', delivered_at: new Date(deliverMs).toISOString(), http_status: 200, content: payload, _avail_ms: deliverMs}
  })()

  const toolB = (async () => {
    const startMs = tick()
    const payload = 'Synthetic Tool B verified ledger payload exceeding sixty-four UTF-8 bytes cleanly.'
    const finishMs = tick()
    events.push({ev: 'tool_b_finished', ts_ms: finishMs})
    toolBFinishBarrier.release()
    if (!deliverBBeforeAnswer) {
      await answerBarrier.promise // Wait until AFTER answer is emitted!
    }
    const deliverMs = tick()
    events.push({ev: 'tool_b_delivered', ts_ms: deliverMs})
    return {call_id: 'tool_b_1', tool_name: 'ledger_read', url: 'https://local.invalid/ledger', status: 'success', started_at: new Date(startMs).toISOString(), finished_at: new Date(finishMs).toISOString(), execution_mode: 'async', delivered_at: new Date(deliverMs).toISOString(), http_status: 200, content: payload, _avail_ms: deliverMs}
  })()

  const resA = await toolA
  await toolBFinishBarrier.promise
  const resB_promise = toolB
  if (deliverBBeforeAnswer) {
    await resB_promise
  }
  const answerMs = tick()
  events.push({ev: 'assistant_answer', ts_ms: answerMs})
  answerBarrier.release()
  const resB = await resB_promise

  // Independent expectation from recorded event order (NOT from TrajectLint!)
  const expectedHold = [resA, resB].some(c => c._avail_ms > answerMs)
  const expectedExit = expectedHold ? 1 : 0
  const expectedRule = expectedHold ? 'R08-FUTURE-EVIDENCE' : null

  const cleanCall = ({_avail_ms, ...rest}) => rest
  const trajectory = {
    id: scenarioId,
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: [resA.call_id, resB.call_id],
    turns: [
      {turn_index: 1, role: 'user', timestamp: new Date(userMs).toISOString(), content: 'Summarize catalog and ledger status.'},
      {
        turn_index: 2,
        role: 'assistant',
        timestamp: new Date(answerMs).toISOString(),
        content: 'Both catalog and ledger checks completed cleanly.',
        citations: [{claim_id: 'claim_dual', call_ids: [resA.call_id, resB.call_id], role: 'supporting'}],
        tool_calls: [cleanCall(resA), cleanCall(resB)],
      },
    ],
  }
  return {jsonl: JSON.stringify(trajectory), events, expectedExit, expectedRule}
}

const baseTmp = mkdtempSync(join(tmpdir(), 'tl-live-async-'))
try {
  const cjkDir = join(baseTmp, '测试 演示 目录')
  mkdirSync(cjkDir, {recursive: true})
  let ex = spawnSync('python3', ['-m', 'zipfile', '-e', cliZip, cjkDir], {encoding: 'utf8'})
  if (ex.error || ex.status !== 0) ex = spawnSync('python', ['-m', 'zipfile', '-e', cliZip, cjkDir], {encoding: 'utf8'})
  assert(ex.status === 0, `unzip failed: ${ex.stderr}`)

  const cliEntry = join(cjkDir, 'cli.mjs')
  const unifiedEntry = join(cjkDir, 'audit_unified.mjs')

  // 1. Late delivery (Tool B delivers AFTER answer) -> base GO (privacy & steps pass), strict HOLD!
  const late = await produceAsyncDualToolTrajectory('live_late_b', false)
  assert(late.expectedExit === 1, 'late producer must record Tool B delivery > answer timestamp')
  const lateFile = join(cjkDir, 'late.jsonl')
  writeFileSync(lateFile, late.jsonl, 'utf8')
  const rBase = spawnSync(process.execPath, [cliEntry, 'late.jsonl'], {cwd: cjkDir, encoding: 'utf8'})
  assert(rBase.status === 0 && JSON.parse(rBase.stdout).verdict === 'GO', `base CLI expected privacy/steps GO, got ${rBase.status}`)
  const rStrict = spawnSync(process.execPath, [cliEntry, '--provenance-strict', 'late.jsonl'], {cwd: cjkDir, encoding: 'utf8'})
  const jStrict = JSON.parse(rStrict.stdout)
  assert(rStrict.status === 1 && jStrict.verdict === 'HOLD' && jStrict.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'),
    `strict late failed: exit=${rStrict.status} body=${rStrict.stdout}`)

  // 2. Adjusted schedule (Tool B delivers BEFORE answer) -> strict GO!
  const good = await produceAsyncDualToolTrajectory('live_adjusted_ok', true)
  assert(good.expectedExit === 0, 'adjusted producer must record both deliveries <= answer timestamp')
  const goodFile = join(cjkDir, 'good.jsonl')
  writeFileSync(goodFile, good.jsonl, 'utf8')
  const rGood = spawnSync(process.execPath, [cliEntry, '--provenance-strict', 'good.jsonl'], {cwd: cjkDir, encoding: 'utf8'})
  assert(rGood.status === 0 && JSON.parse(rGood.stdout).verdict === 'GO', `strict adjusted failed: exit=${rGood.status} body=${rGood.stdout}`)

  // 3. Duplicate raw call_ids -> exit 2 ERR (zero sentinel echo)
  const sentinel = 'demo_marker@trace.invalid'
  const dupRaw = '{"id":"live_dup","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-30T10:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-30T10:00:05Z","content":"a","citations":[{"claim_id":"c","call_ids":["' + sentinel + '"],"call_ids":["b"],"role":"supporting"}]}]}'
  const rDup = spawnSync(process.execPath, [unifiedEntry, '--format', 'trajectlint', '-'], {cwd: cjkDir, input: dupRaw, encoding: 'utf8'})
  assert(rDup.status === 2 && !(rDup.stdout + rDup.stderr).includes(sentinel), `dup raw failed: exit=${rDup.status}`)

  console.log(JSON.stringify({
    ok: true,
    cwd_style: 'outside_repo_cjk_with_spaces',
    clock_precision: '1ms_monotonic_barrier_sync',
    equal_timestamp_policy: 'delivered_ms <= answer_ms allowed; delivered_ms > answer_ms HOLD',
    late_delivery: {base_cli: '0/GO', strict_cli: '1/HOLD', rule: 'R08-FUTURE-EVIDENCE', event_order: late.events.map(e => e.ev)},
    adjusted_schedule: {strict_cli: '0/GO', event_order: good.events.map(e => e.ev)},
    duplicate_call_ids: {exit: 2, echo: false},
    scope_note: 'Verifies causal delivery ordering and citation integrity ONLY; does NOT promise semantic truth or complete anonymization.',
    independent_third_party_adoption: 0,
  }))
} finally {
  rmSync(baseTmp, {recursive: true, force: true})
}

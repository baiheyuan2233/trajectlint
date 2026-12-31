import {spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Real overlapping dual-tool async producer demonstration (Stage D).
// Honest layer separation:
//   - Audit engine: Pure MoonBit (version read from root `moon.mod`, compiled JS release bridge inside CLI bundle)
//   - Orchestration runtime: Node.js JavaScript Promise barrier scheduler (offline synthetic tools)
//   - Integration kind: Self-built demo (`independent_third_party_adoption: 0`)
// True execution overlap guarantee:
//   - BOTH Tool A and Tool B MUST emit `tool_a_started` / `tool_b_started` and pass the shared
//     `bothStarted` barrier BEFORE either tool is permitted to complete (`tool_*_finished`).
//   - Separates real wall-clock/hrtime (`wall_ms`, `hr_us`) from logical event sequence (`seq`).
//   - Projects causal RFC 3339 timestamps deterministically from logical order (`t0_wall_ms + seq * 1000`)
//     so sub-millisecond OS jitter never creates spurious ties while real overlap is asserted directly.
// - Runs unpacked CLI bundle from an outside-repo CJK + spaces working directory (`测试 演示 目录`).

const assert = (c, m) => { if (!c) { console.error('LIVE_ASYNC_DEMO_FAILED:', m); process.exit(1) } }
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const cliZip = resolve(`_build/publish/trajectlint-cli-${ver}.zip`)
assert(existsSync(cliZip), `CLI bundle missing: ${cliZip}`)

function makeBarrier() {
  let release
  const promise = new Promise(r => { release = r })
  return {promise, release}
}

async function produceOverlappingDualToolTrajectory(scenarioId, deliverBBeforeAnswer) {
  const t0Wall = Date.now()
  const t0Hr = process.hrtime.bigint()
  let seqCounter = 0
  const events = []
  const record = ev => {
    seqCounter++
    const entry = {
      seq: seqCounter,
      ev,
      wall_ms: Date.now(),
      hr_us: Number((process.hrtime.bigint() - t0Hr) / 1000n),
    }
    events.push(entry)
    return entry
  }

  const aStarted = makeBarrier()
  const bStarted = makeBarrier()
  const bothStarted = Promise.all([aStarted.promise, bStarted.promise])
  const toolBFinished = makeBarrier()
  const answerEmitted = makeBarrier()

  const userEv = record('user_prompt')

  const toolA = (async () => {
    const startEv = record('tool_a_started')
    aStarted.release()
    await bothStarted // MUST wait until Tool B has ALSO started!
    const payload = 'Synthetic Tool A verified catalog payload exceeding sixty-four UTF-8 bytes cleanly.'
    const finishEv = record('tool_a_finished')
    const deliverEv = record('tool_a_delivered')
    return {
      call_id: 'tool_a_1', tool_name: 'catalog_read', url: 'https://local.invalid/catalog', status: 'success',
      startEv, finishEv, deliverEv, payload,
    }
  })()

  const toolB = (async () => {
    const startEv = record('tool_b_started')
    bStarted.release()
    await bothStarted // MUST wait until Tool A has ALSO started!
    const payload = 'Synthetic Tool B verified ledger payload exceeding sixty-four UTF-8 bytes cleanly.'
    const finishEv = record('tool_b_finished')
    toolBFinished.release()
    if (!deliverBBeforeAnswer) {
      await answerEmitted.promise // Hold delivery until AFTER assistant answer!
    }
    const deliverEv = record('tool_b_delivered')
    return {
      call_id: 'tool_b_1', tool_name: 'ledger_read', url: 'https://local.invalid/ledger', status: 'success',
      startEv, finishEv, deliverEv, payload,
    }
  })()

  const resA = await toolA
  await toolBFinished.promise
  if (deliverBBeforeAnswer) {
    await toolB
  }
  const ansEv = record('assistant_answer')
  answerEmitted.release()
  const resB = await toolB

  // Assert TRUE execution overlap in recorded event sequence:
  // Tool A started before Tool B finished AND Tool B started before Tool A finished!
  const overlapVerified =
    resA.startEv.seq < resB.finishEv.seq &&
    resB.startEv.seq < resA.finishEv.seq
  assert(overlapVerified, `true overlap not achieved: ${JSON.stringify(events)}`)

  // Map logical sequence to deterministic RFC 3339 timestamps (documented projection)
  const projTs = ev => new Date(t0Wall + ev.seq * 1000).toISOString()

  // Independent expectation from recorded logical event order (NEVER from TrajectLint!)
  const expectedHold = [resA, resB].some(c => c.deliverEv.seq > ansEv.seq)
  const expectedExit = expectedHold ? 1 : 0

  const toCall = c => ({
    call_id: c.call_id,
    tool_name: c.tool_name,
    url: c.url,
    status: c.status,
    started_at: projTs(c.startEv),
    finished_at: projTs(c.finishEv),
    execution_mode: 'async',
    delivered_at: projTs(c.deliverEv),
    http_status: 200,
    content: c.payload,
  })

  const trajectory = {
    id: scenarioId,
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: [resA.call_id, resB.call_id],
    turns: [
      {turn_index: 1, role: 'user', timestamp: projTs(userEv), content: 'Summarize catalog and ledger status.'},
      {
        turn_index: 2,
        role: 'assistant',
        timestamp: projTs(ansEv),
        content: 'Both catalog and ledger checks completed cleanly.',
        citations: [{claim_id: 'claim_dual', call_ids: [resA.call_id, resB.call_id], role: 'supporting'}],
        tool_calls: [toCall(resA), toCall(resB)],
      },
    ],
  }
  return {jsonl: JSON.stringify(trajectory), events, overlapVerified, expectedExit}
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

  // 1. Late delivery (Tool B starts overlapped with A, delivers AFTER answer) -> base GO, strict HOLD!
  const late = await produceOverlappingDualToolTrajectory('live_late_b', false)
  assert(late.expectedExit === 1, 'late producer must record Tool B delivery after answer seq')
  writeFileSync(join(cjkDir, 'late.jsonl'), late.jsonl, 'utf8')
  const rBase = spawnSync(process.execPath, [cliEntry, 'late.jsonl'], {cwd: cjkDir, encoding: 'utf8'})
  assert(rBase.status === 0 && JSON.parse(rBase.stdout).verdict === 'GO', `base CLI expected GO, got ${rBase.status}`)
  const rStrict = spawnSync(process.execPath, [cliEntry, '--provenance-strict', 'late.jsonl'], {cwd: cjkDir, encoding: 'utf8'})
  const jStrict = JSON.parse(rStrict.stdout)
  assert(rStrict.status === 1 && jStrict.verdict === 'HOLD' && jStrict.findings.some(f => f.rule_id === 'R08-FUTURE-EVIDENCE'),
    `strict late failed: exit=${rStrict.status} body=${rStrict.stdout}`)

  // 2. Adjusted schedule (both tools start overlapped, both deliver BEFORE answer) -> strict GO!
  const good = await produceOverlappingDualToolTrajectory('live_adjusted_ok', true)
  assert(good.expectedExit === 0, 'adjusted producer must record both deliveries before answer seq')
  writeFileSync(join(cjkDir, 'good.jsonl'), good.jsonl, 'utf8')
  const rGood = spawnSync(process.execPath, [cliEntry, '--provenance-strict', 'good.jsonl'], {cwd: cjkDir, encoding: 'utf8'})
  assert(rGood.status === 0 && JSON.parse(rGood.stdout).verdict === 'GO', `strict adjusted failed: exit=${rGood.status} body=${rGood.stdout}`)

  // 3. Duplicate raw call_ids -> exit 2 ERR (zero sentinel echo)
  const sentinel = 'demo_marker@trace.invalid'
  const dupRaw = '{"id":"live_dup","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-30T10:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-30T10:00:05Z","content":"a","citations":[{"claim_id":"c","call_ids":["' + sentinel + '"],"call_ids":["b"],"role":"supporting"}]}]}'
  const rDup = spawnSync(process.execPath, [unifiedEntry, '--format', 'trajectlint', '-'], {cwd: cjkDir, input: dupRaw, encoding: 'utf8'})
  assert(rDup.status === 2 && !(rDup.stdout + rDup.stderr).includes(sentinel), `dup raw failed: exit=${rDup.status}`)

  console.log(JSON.stringify({
    ok: true,
    audit_engine: `Pure MoonBit (trajectlint@${ver} compiled JS release bridge)`,
    orchestration_runtime: 'Node.js JavaScript Promise barrier scheduler (offline synthetic tools)',
    integration_kind: 'self_built_demo',
    cwd_style: 'outside_repo_cjk_with_spaces',
    overlap_verified: late.overlapVerified && good.overlapVerified,
    timestamp_mapping: 'projected_causal_ms = t0_wall_ms + seq * 1000 (separates real wall_ms/hr_us from logical seq)',
    equal_timestamp_policy: 'delivered_seq <= answer_seq allowed; delivered_seq > answer_seq HOLD',
    late_delivery: {base_cli: '0/GO', strict_cli: '1/HOLD', rule: 'R08-FUTURE-EVIDENCE', event_order: late.events.map(e => e.ev), events: late.events},
    adjusted_schedule: {strict_cli: '0/GO', event_order: good.events.map(e => e.ev), events: good.events},
    duplicate_call_ids: {exit: 2, echo: false},
    scope_note: 'Verifies causal delivery ordering and citation integrity ONLY; does NOT promise semantic truth or complete anonymization.',
    independent_third_party_adoption: 0,
  }))
} finally {
  rmSync(baseTmp, {recursive: true, force: true})
}

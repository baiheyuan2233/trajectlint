import {spawnSync} from 'node:child_process'
import {readFileSync} from 'node:fs'
import {redact} from '../_build/js/debug/build/cmd/bridge/bridge.js'

// 60-second reproducible demo:
// Shows an Agent trajectory that is privacy-clean, matches expected tool steps,
// and passes legacy trajectory-level GO — yet cites future evidence from a later turn.
// Requires `moon build --target js` beforehand.

function assert(cond, msg) {
  if (!cond) {
    console.error('DEMO ASSERTION FAILED:', msg)
    process.exit(1)
  }
}

function runCli(args) {
  const res = spawnSync(process.execPath, ['cli.mjs', ...args], {encoding: 'utf8'})
  if (res.error) throw res.error
  const report = JSON.parse(res.stdout || res.stderr)
  return {status: res.status, raw: res.stdout + res.stderr, report}
}

const badFile = 'examples/future_evidence.jsonl'
const fixedFile = 'examples/future_evidence_fixed.jsonl'
const badRaw = readFileSync(badFile, 'utf8')
const badObj = JSON.parse(badRaw.trim())

// Beat 1 (0–10s): Privacy check passes
const cleanTexts = badObj.turns.every(t =>
  redact(t.content) === t.content &&
  (t.tool_calls ?? []).every(c =>
    redact(c.url) === c.url &&
    redact(c.content) === c.content &&
    redact(c.error_snippet ?? '') === (c.error_snippet ?? ''),
  ),
)
assert(cleanTexts, 'expected synthetic demo fixture to be privacy-clean')

// Beat 2 (10–20s): Expected tool-step sequence check passes
const actualSteps = badObj.turns.flatMap(t => (t.tool_calls ?? []).map(c => c.tool_name))
const expectedSteps = ['http_fetch', 'http_fetch']
const stepsOk = JSON.stringify(actualSteps) === JSON.stringify(expectedSteps)
assert(stepsOk, `expected steps ${JSON.stringify(expectedSteps)}, got ${JSON.stringify(actualSteps)}`)

// Beat 3 (20–32s): Legacy trajectory-level audit returns GO (100/100)
const legacy = runCli([badFile])
assert(legacy.status === 0 && legacy.report.verdict === 'GO' && legacy.report.score === 100, 'legacy mode should return GO 100')

// Beat 4 (32–48s): Strict answer-level provenance catches future evidence citation
const strictBad = runCli(['--provenance-strict', badFile])
const futureFinding = strictBad.report.findings.find(
  f => f.rule_id === 'R08-FUTURE-EVIDENCE' && f.location === 'turn[2].citations[1].call[1]',
)
assert(strictBad.status === 1 && strictBad.report.verdict === 'HOLD' && strictBad.report.score === 75, 'strict mode should HOLD 75')
assert(!!futureFinding, 'expected R08-FUTURE-EVIDENCE at turn[2].citations[1].call[1]')
assert(strictBad.report.provenance.failed_citations === 1 && strictBad.report.provenance.verified_citations === 1, 'expected failed=1 verified=1')
assert(!strictBad.raw.includes('call_2') && !strictBad.raw.includes('claim_b_latency'), 'report must not echo raw IDs')

// Beat 5 (48–60s): Fixed trajectory (turn 2 cites call_1, turn 4 cites call_1 + call_2) passes strict GO
const strictFixed = runCli(['--provenance-strict', fixedFile])
assert(strictFixed.status === 0 && strictFixed.report.verdict === 'GO' && strictFixed.report.score === 100, 'fixed control should pass GO 100')
assert(strictFixed.report.provenance.verified_citations === 3 && strictFixed.report.provenance.failed_citations === 0, 'expected verified=3 failed=0')

console.log('=== TrajectLint 60s Demo: Can This Answer Be Supported by Then-Available Evidence? ===')
console.log('[00-10s] trajectlint redact (指定字段未命中)          : PASS (clean=true, 0 leaks)')
console.log(`[10-20s] 本地步骤名对照 (expected http_fetch x2)    : PASS (actual=${JSON.stringify(actualSteps)})`)
console.log(`[20-32s] Default audit_jsonl (trajectory-level)     : ${legacy.report.verdict} (${legacy.report.score}/100, exit=${legacy.status}) <-- MISSED cross-turn contradiction`)
console.log(`[32-48s] --provenance-strict (answer-level)         : ${strictBad.report.verdict} (${strictBad.report.score}/100, exit=${strictBad.status}) @ ${futureFinding.location} (${futureFinding.rule_id})`)
console.log(`         why rejected: answer cited a call whose available timestamp is 9000 ms in the future (zero raw ID echo)`)
console.log(`[48-60s] Fixed control (--provenance-strict)        : ${strictFixed.report.verdict} (${strictFixed.report.score}/100, exit=${strictFixed.status}, verified=${strictFixed.report.provenance.verified_citations}, failed=${strictFixed.report.provenance.failed_citations})`)
console.log(JSON.stringify({
  ok: true,
  privacy_clean: cleanTexts,
  steps_ok: stepsOk,
  legacy_verdict: legacy.report.verdict,
  strict_bad_verdict: strictBad.report.verdict,
  strict_bad_rule: futureFinding.rule_id,
  strict_bad_location: futureFinding.location,
  strict_bad_counts: strictBad.report.provenance,
  strict_fixed_verdict: strictFixed.report.verdict,
  strict_fixed_counts: strictFixed.report.provenance,
}))

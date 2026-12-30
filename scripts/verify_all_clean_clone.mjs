// One-command clean-clone verification runner covering core MoonBit targets,
// boundary regressions, Chrome CDP (mock + real), 5-policy experiments,
// PocketFlow decision-snapshot E2E, CLI, old 8+5 review suites, both archives,
// and all 4 integration subprojects.
import {spawnSync} from 'node:child_process'
import {resolve} from 'node:path'

function runStep(name, cmd, args, cwd = process.cwd()) {
  const res = spawnSync(cmd, args, {cwd, stdio: 'inherit', shell: process.platform === 'win32' && cmd === 'moon'})
  if (res.error) throw res.error
  if (res.status !== 0) {
    console.error(`FAIL [${res.status}] ${name}`)
    process.exit(res.status || 1)
  }
  console.log(`PASS ${name}`)
}

const root = process.cwd()
const steps = [
  ['moon check --deny-warn', 'moon', ['check', '--deny-warn']],
  ['moon test wasm-gc debug', 'moon', ['test', '--target', 'wasm-gc']],
  ['moon test js debug', 'moon', ['test', '--target', 'js']],
  ['moon test wasm debug', 'moon', ['test', '--target', 'wasm']],
  ['moon test wasm-gc release', 'moon', ['test', '--target', 'wasm-gc', '--release']],
  ['moon test js release', 'moon', ['test', '--target', 'js', '--release']],
  ['moon test wasm release', 'moon', ['test', '--target', 'wasm', '--release']],
  ['build js debug', 'moon', ['build', '--target', 'js']],
  ['build js release', 'moon', ['build', '--target', 'js', '--release']],
  ['build wasm-gc release', 'moon', ['build', '--target', 'wasm-gc', '--release']],
  ['run cmd/main js', 'moon', ['run', 'cmd/main', '--target', 'js']],
  ['build_lab', process.execPath, ['scripts/build_lab.mjs']],
  ['verify_lab', process.execPath, ['scripts/verify_lab.mjs']],
  ['verify_delivery_pairs', process.execPath, ['scripts/verify_delivery_pairs.mjs']],
  ['verify_wait', process.execPath, ['scripts/verify_wait.mjs']],
  ['verify_wait_ledger_and_pairing', process.execPath, ['scripts/verify_wait_ledger_and_pairing.mjs']],
  ['verify_causal', process.execPath, ['scripts/verify_causal.mjs']],
  ['verify_minimizer', process.execPath, ['scripts/verify_minimizer.mjs']],
  ['verify_policy_lab', process.execPath, ['scripts/verify_policy_lab.mjs']],
  ['demo_partial_wait', process.execPath, ['scripts/demo_partial_wait.mjs']],
  ['eval_wait_first_virtual', process.execPath, ['scripts/eval_wait_first_virtual.mjs']],
  ['demo_staged_async_prediction', process.execPath, ['scripts/demo_staged_async_prediction.mjs']],
  ['verify_external_pocketflow', process.execPath, ['scripts/verify_external_pocketflow.mjs']],
  ['verify_field_binding_contract', process.execPath, ['scripts/verify_field_binding_contract.mjs']],
  ['demo_pocketflow_decision_tradeoff', process.execPath, ['scripts/demo_pocketflow_decision_tradeoff.mjs']],
  ['verify_workbench', process.execPath, ['scripts/verify_workbench.mjs']],
  ['verify_cdp_launcher', process.execPath, ['scripts/verify_cdp_launcher.mjs']],
  ['verify_workbench_browser', process.execPath, ['scripts/verify_workbench_browser.mjs']],
  ['eval_fault_diagnosis --ci', process.execPath, ['scripts/eval_fault_diagnosis.mjs', '--ci']],
  ['cli.test.mjs', process.execPath, ['--test', 'cli.test.mjs']],
  ['verify_external (old 8+5)', process.execPath, ['scripts/verify_external.mjs']],
  ['demo_60s', process.execPath, ['scripts/demo_60s.mjs']],
  ['verify_package', process.execPath, ['scripts/verify_package.mjs']],
  ['integration/consumer check', 'moon', ['check', '--target', 'js', '--deny-warn'], resolve(root, 'integration/consumer')],
  ['integration/consumer js', 'moon', ['run', '.', '--target', 'js'], resolve(root, 'integration/consumer')],
  ['integration/consumer wasm-gc', 'moon', ['run', '.', '--target', 'wasm-gc'], resolve(root, 'integration/consumer')],
  ['integration/demo_60s check', 'moon', ['check', '--target', 'js', '--deny-warn'], resolve(root, 'integration/demo_60s')],
  ['integration/demo_60s js', 'moon', ['run', '.', '--target', 'js'], resolve(root, 'integration/demo_60s')],
  ['integration/demo_60s wasm-gc', 'moon', ['run', '.', '--target', 'wasm-gc'], resolve(root, 'integration/demo_60s')],
  ['integration/field_binding_consumer check', 'moon', ['check', '--target', 'js', '--deny-warn'], resolve(root, 'integration/field_binding_consumer')],
  ['integration/field_binding_consumer js', 'moon', ['run', '.', '--target', 'js'], resolve(root, 'integration/field_binding_consumer')],
  ['integration/field_binding_consumer wasm-gc', 'moon', ['run', '.', '--target', 'wasm-gc'], resolve(root, 'integration/field_binding_consumer')],
  ['integration/moon_trace check', 'moon', ['check', '--deny-warn'], resolve(root, 'integration/moon_trace')],
  ['integration/moon_trace test js', 'moon', ['test', '--target', 'js'], resolve(root, 'integration/moon_trace')],
  ['integration/moon_trace test wasm-gc', 'moon', ['test', '--target', 'wasm-gc'], resolve(root, 'integration/moon_trace')],
  ['integration/moon_trace build js', 'moon', ['build', '--target', 'js'], resolve(root, 'integration/moon_trace')],
  ['integration/moon_trace build js rel', 'moon', ['build', '--target', 'js', '--release'], resolve(root, 'integration/moon_trace')],
  ['integration/openhands check', 'moon', ['check', '--deny-warn'], resolve(root, 'integration/openhands')],
  ['integration/openhands test js', 'moon', ['test', '--target', 'js'], resolve(root, 'integration/openhands')],
  ['integration/openhands test wasm-gc', 'moon', ['test', '--target', 'wasm-gc'], resolve(root, 'integration/openhands')],
  ['integration/openhands build js', 'moon', ['build', '--target', 'js'], resolve(root, 'integration/openhands')],
  ['integration/openhands build js rel', 'moon', ['build', '--target', 'js', '--release'], resolve(root, 'integration/openhands')],
  ['verify_moon_trace_cases', process.execPath, ['scripts/verify_moon_trace_cases.mjs']],
  ['verify_pair_cases', process.execPath, ['scripts/verify_pair_cases.mjs']],
  ['run_moon_trace_eval', process.execPath, ['scripts/run_moon_trace_eval.mjs']],
  ['verify_eval_pipeline', process.execPath, ['scripts/verify_eval_pipeline.mjs']],
  ['verify_stream_equivalence', process.execPath, ['scripts/verify_stream_equivalence.mjs']],
  ['verify_stream_diff', process.execPath, ['scripts/verify_stream_diff.mjs']],
  ['verify_b2_diff', process.execPath, ['scripts/verify_b2_diff.mjs']],
  ['verify_stress_equiv', process.execPath, ['scripts/verify_stress_equiv.mjs']],
  ['verify_cli_contracts', process.execPath, ['scripts/verify_cli_contracts.mjs']],
  ['eval_pipeline', process.execPath, ['scripts/eval_pipeline.mjs']],
  ['build_cli_bundle', process.execPath, ['scripts/build_cli_bundle.mjs']],
  ['verify_cli_bundle', process.execPath, ['scripts/verify_cli_bundle.mjs']],
  ['verify_parity', process.execPath, ['scripts/verify_parity.mjs']],
]

for (const [name, cmd, args, cwd] of steps) {
  runStep(name, cmd, args, cwd || root)
}
console.log(JSON.stringify({ok: true, steps_passed: steps.length}))

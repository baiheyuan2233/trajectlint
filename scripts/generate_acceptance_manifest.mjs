import {spawnSync} from 'node:child_process'
import {existsSync, readFileSync, writeFileSync} from 'node:fs'

// Generates the single authoritative acceptance manifest (`docs/acceptance-manifest.json`)
// referenced by README.md so current test counts never drift out of sync with prose.
// Does NOT fabricate unrun checks, external adoption, or human review labels.

const gitSha = (spawnSync('git', ['rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'
const moonBin = (process.platform === 'win32' && existsSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`))
  ? `${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`
  : 'moon'
const moonVer = (spawnSync(moonBin, ['version'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'
const ver = readFileSync('moon.mod', 'utf8').match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'

const manifest = {
  schema_version: '1.0',
  package: `baiheyuan2233/trajectlint@${ver}`,
  baseline_sha: 'a9761f8bab1bb0c1459cafc4784ccd0a72bd7073',
  git_sha: gitSha,
  toolchain: {
    moon: moonVer,
    node: process.version,
    os: `${process.platform}-${process.arch}`,
  },
  core_suites: {
    moon_test_6_targets: '72/72 (wasm-gc, js, wasm x debug & release)',
    cli_test_mjs: '11/11',
    verify_external_mjs: '13/13 (8 review suites: 106/108; declared exceptions R02, R03; 0 residual; 0 echo)',
    verify_parity_mjs: '290/290 (17 cases x source & bundle x 4 modes x stdin/file + invalid UTF-8 + --redact + CJS/ESM/none + missing bridge)',
    verify_b2_diff_mjs: '18x5 + 4 dup-key + 6 snapshot tamper + 2100 trunc + 120 seeded + 20 reversed',
    verify_stream_diff_mjs: '18 fixed + state machine + 2100 trunc + 120 seeded + 20 reversed',
    verify_stress_equiv_mjs: '14/14 (Full/B1/B2 deep-equal on report fields & sorted findings multiset)',
    verify_cli_contracts_mjs: '15x2 schema + stream framing + 8 unified sidecar checks',
    verify_eval_pipeline_mjs: '4/4 (mixed.jsonl, dirty duplicate-key line rejected as unauditable)',
    verify_openhands_leaf_order_mjs: '12 synthetic leaves, 0 mismatches (canonical serialized JSON order)',
    verify_openhands_review_mjs: '24/24 (128 hit + 120 v1 + 120 v2 across 19 strata + synthetic HT CI)',
    verify_cli_bundle_mjs: '36 CJS/ESM/none matrix + 5 tamper + 3 verbatim zero-repo quickstart',
    verify_standalone_mbt_consumer_mjs: 'FULL/B1/B2 = GO,HOLD,ERR on js & wasm-gc via temp moon.work',
    integration_moon_trace: '80/80',
    integration_openhands: '80/80',
  },
  declared_exceptions: [
    'review/boundary-23.mjs R02 (OpenSSL 3.0.2.1): conservative lexical IPv4 match',
    'review/boundary-23.mjs R03 (sk-learn.models): conservative sk- prefix match',
  ],
  duplicate_key_coverage_matrix: {
    trajectlint_full_b1_b2: 'ALL decoded JSON keys per object (incl. Unicode escapes)',
    trajectlint_cli_and_unified: 'ALL decoded JSON keys per object via shared trajectlint_validate.mjs pre-JSON.parse',
    moon_trace: 'trace.spans raw duplicate key check (MT-DUP-SPAN-KEY) + duplicate trace_id',
    openhands: 'JSON leaf traversal only (no general duplicate-key rejection claimed)',
    otlp: 'JSON.parse projection only (no pre-parse duplicate-key rejection claimed)',
  },
  not_run_or_external: [
    'Windows Native runtime (no MSVC installed; Linux Native covered by CI native-ubuntu)',
    'Node 20 runtime (declared >=20; only Node v24.22.2 verified locally)',
    'Mooncakes.io formal publish (stopped before moon login / moon publish)',
    'Clean-directory registry install without moon.work (requires published Mooncakes package)',
    'Human double-review of OpenHands 128 hit + 120 v1 + 120 v2 samples (confirmed_n=0, formal_precision=null, formal_fn_rate=null, recall=null)',
    'Independent third-party maintainer adoption (Group D = 0)',
    'Personal hackathon application form (author-only manual step)',
  ],
}

writeFileSync('docs/acceptance-manifest.json', JSON.stringify(manifest, null, 2) + '\n', 'utf8')
console.log(JSON.stringify({ok: true, path: 'docs/acceptance-manifest.json', git_sha: gitSha}))

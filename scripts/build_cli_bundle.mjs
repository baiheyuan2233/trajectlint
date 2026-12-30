import {spawnSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'

// Builds a standalone LOCAL offline CLI distribution archive (`_build/publish/trajectlint-cli-<ver>.zip`).
// Explicitly distinct from the pure MoonBit library package (`baiheyuan2233-trajectlint-<ver>.zip`)
// — NEVER claims these JS/CLI artifacts are inside Mooncakes.
// All ESM bridges are emitted with `.mjs` extension plus an explicit `"type": "module"` package.json
// so the unpacked bundle runs identically inside CommonJS, ESM, or unconfigured parent projects.

const modText = readFileSync('moon.mod', 'utf8')
const ver = modText.match(/version\s*=\s*"([^"]+)"/)?.[1] ?? '0.2.0'
const gitSha = (spawnSync('git', ['rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout ?? '').trim() || 'unknown'
const nodeVer = process.version
let moonVer = (spawnSync('moon', ['version'], {encoding: 'utf8'}).stdout ?? '').trim()
if (!moonVer && process.platform === 'win32') {
  moonVer = (spawnSync(`${process.env.USERPROFILE}\\.moon\\bin\\moon.exe`, ['version'], {encoding: 'utf8'}).stdout ?? '').trim()
}
moonVer = moonVer || 'unknown'

const SOURCES = [
  ['cli.mjs', 'cli.mjs'],
  ['trajectlint_validate.mjs', 'trajectlint_validate.mjs'],
  ['scripts/audit_unified.mjs', 'audit_unified.mjs'],
  ['examples/future_evidence.jsonl', 'examples/future_evidence.jsonl'],
  ['examples/future_evidence_fixed.jsonl', 'examples/future_evidence_fixed.jsonl'],
  ['_build/js/release/build/cmd/bridge/bridge.js', 'bridges/trajectlint.mjs'],
  ['integration/_build/js/release/build/baiheyuan2233/trajectlint_moon_trace/cmd/bridge/bridge.js', 'bridges/moon_trace.mjs'],
  ['integration/_build/js/release/build/baiheyuan2233/trajectlint_openhands/cmd/bridge/bridge.js', 'bridges/openhands.mjs'],
  ['LICENSE', 'LICENSE'],
]

for (const [src] of SOURCES) {
  if (!existsSync(src)) {
    throw new Error(`Missing required build artifact for CLI bundle: ${src}`)
  }
}

const outDir = resolve('_build/publish')
mkdirSync(outDir, {recursive: true})
const zipPath = join(outDir, `trajectlint-cli-${ver}.zip`)
if (existsSync(zipPath)) rmSync(zipPath, {force: true})

const stage = mkdtempSync(join(tmpdir(), 'tl-cli-bundle-'))
try {
  mkdirSync(join(stage, 'bridges'), {recursive: true})
  mkdirSync(join(stage, 'examples'), {recursive: true})
  const fileHashes = {}
  for (const [src, dst] of SOURCES) {
    // Normalize CRLF -> LF on all text entries for cross-OS deterministic zip SHA-256.
    const rawText = readFileSync(src, 'utf8').replace(/\r\n/g, '\n')
    const data = Buffer.from(rawText, 'utf8')
    writeFileSync(join(stage, dst), data)
    fileHashes[dst] = createHash('sha256').update(data).digest('hex')
  }

  const pkgJson = JSON.stringify({
    name: 'trajectlint-cli',
    version: ver,
    private: true,
    type: 'module',
    license: 'Apache-2.0',
    engines: {node: '>=20'},
  }, null, 2) + '\n'
  writeFileSync(join(stage, 'package.json'), pkgJson, 'utf8')
  fileHashes['package.json'] = createHash('sha256').update(readFileSync(join(stage, 'package.json'))).digest('hex')

  const cliReadme = `# TrajectLint Standalone Offline CLI (${ver})

> Local offline CLI distribution archive — **separate** from the pure MoonBit library package on Mooncakes (\`baiheyuan2233/trajectlint@${ver}\`). These JS/MJS bundles are **NOT** included in the Mooncakes library archive.

## Runtime Requirement & Verification Status
- Declared: \`Node.js >= 20\` (zero npm dependencies, zero network access required, read-only by default).
- Locally verified on: **${nodeVer}** (Node 20 runtime is **NOT** locally verified when absent).
- Works identically under parent \`"type": "commonjs"\`, \`"type": "module"\`, or no \`package.json\`:
  all three MoonBit JS release bridges are shipped as \`.mjs\` alongside an explicit \`package.json\` (\`"type": "module"\`) and shared validator \`trajectlint_validate.mjs\`.

## Zero-Repo Quickstart (run inside this unpacked directory)
\`\`\`sh
# 1. Future-evidence trajectory -> exit 1 (HOLD, R08-FUTURE-EVIDENCE)
node cli.mjs --provenance-strict --stream examples/future_evidence.jsonl

# 2. Fixed early-evidence control -> exit 0 (GO)
node cli.mjs --provenance-strict --stream examples/future_evidence_fixed.jsonl

# 3. Conflicting duplicate call_ids via stdin -> exit 2 (structured JSON stderr)
echo '{"id":"t","overall_status":"success","turns":[{"turn_index":1,"role":"user","timestamp":"2026-12-29T10:00:00Z","content":"q"},{"turn_index":2,"role":"assistant","timestamp":"2026-12-29T10:00:05Z","content":"a","citations":[{"claim_id":"c","call_ids":["a"],"call_ids":["b"],"role":"supporting"}]}]}' | node audit_unified.mjs --format trajectlint -
\`\`\`

## Usage (works from ANY working directory)
- \`node cli.mjs [--stream] [--provenance|--provenance-strict] FILE|-\`
- \`node cli.mjs [--otlp] [--provenance|--provenance-strict] FILE --redact NEW_FILE\`
- \`node audit_unified.mjs [--format auto|trajectlint|moon_trace|openhands] [--sidecar FILE] FILE|-\`

## Exit Codes
- \`0\`: \`GO\` (and \`publishable=true\` when source privacy/coverage applies)
- \`1\`: \`HOLD\` / \`INCOMPLETE\` / \`UNAUDITABLE\` (always emits valid JSON on stdout)
- \`2\`: Invalid arguments, incompatible flag combo, schema/identifier privacy rejection, duplicate JSON key (same object), missing bridge, or parse/I/O error (structured JSON on stderr; zero raw paths or sentinels)

## Integrity Note
- \`manifest.json\` provides a **local self-check SHA-256 table** only — it is **NOT** cryptographic provenance or a signed supply-chain attestation.

## Known Limitations
- Answer-level provenance verifies call existence, availability timestamps, execution mode, and retry recovery chains — NOT semantic entailment.
- OpenHands natural rule hits are NOT human-confirmed leaks (\`human_reviewed_n=0, human_precision=null\`).
- \`--stream\` does not combine with \`--redact\` or \`--otlp\`.
`
  writeFileSync(join(stage, 'CLI-README.md'), cliReadme, 'utf8')
  fileHashes['CLI-README.md'] = createHash('sha256').update(readFileSync(join(stage, 'CLI-README.md'))).digest('hex')

  const manifest = {
    bundle: `trajectlint-cli-${ver}`,
    kind: 'standalone_offline_cli_archive',
    included_in_mooncakes: false,
    version: ver,
    license: 'Apache-2.0',
    runtime: 'Node.js >= 20 (ESM)',
    bridge_format: 'mjs',
    fallback_to_repo_bridges: false,
    build_source: {
      repository: 'https://github.com/baiheyuan2233/trajectlint',
      git_sha: gitSha,
      node_version: nodeVer,
      moon_version: moonVer,
      profile: 'js-release',
    },
    read_only_default: true,
    supported_formats: ['trajectlint', 'moon_trace', 'moon_trace_paired (--sidecar)', 'openhands'],
    exit_codes: {'0': 'GO / publishable', '1': 'HOLD / INCOMPLETE / UNAUDITABLE', '2': 'invalid args / schema / missing bridge / parse / I/O error'},
    uncovered_scope: [
      'Semantic claim entailment is not verified',
      'No third-party maintainer adoption yet (Group D = 0)',
      'No human-reviewed OpenHands labels yet (confirmed_n = 0, formal_precision = null)',
      'Windows Native runtime requires MSVC (verified on Linux Native CI)',
      'Node 20 runtime not locally verified when only Node 24 is installed',
    ],
    files_sha256: Object.fromEntries(Object.entries(fileHashes).sort()),
  }
  writeFileSync(join(stage, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n', 'utf8')

  const filesToZip = [...Object.keys(fileHashes).sort(), 'manifest.json']
  const pyCode = `import zipfile, pathlib, sys
z = zipfile.ZipFile(sys.argv[1], 'w', zipfile.ZIP_DEFLATED)
base = pathlib.Path(sys.argv[2])
for rel in sys.argv[3:]:
    p = base / rel
    zi = zipfile.ZipInfo(rel, (2026, 1, 1, 0, 0, 0))
    zi.compress_type = zipfile.ZIP_DEFLATED
    z.writestr(zi, p.read_bytes())
z.close()`
  let py = spawnSync('python3', ['-c', pyCode, zipPath, stage, ...filesToZip], {encoding: 'utf8'})
  if (py.error || py.status !== 0) {
    py = spawnSync('python', ['-c', pyCode, zipPath, stage, ...filesToZip], {encoding: 'utf8'})
    if (py.error || py.status !== 0) throw new Error(`zip creation failed: ${py.stderr}`)
  }

  const zipBytes = readFileSync(zipPath)
  const zipSha = createHash('sha256').update(zipBytes).digest('hex')
  const sortedEntries = [...filesToZip].sort().map(rel => {
    const b = readFileSync(join(stage, rel))
    return {path: rel, size_bytes: b.length, sha256: createHash('sha256').update(b).digest('hex')}
  })
  const normalizedContentSha = createHash('sha256')
    .update(sortedEntries.map(e => `${e.path}:${e.size_bytes}:${e.sha256}`).join('\n') + '\n', 'utf8')
    .digest('hex')
  const filesJsonPath = join(outDir, `trajectlint-cli-${ver}.files.json`)
  writeFileSync(filesJsonPath, JSON.stringify({
    archive: `_build/publish/trajectlint-cli-${ver}.zip`,
    zip_size_bytes: zipBytes.length,
    zip_sha256: zipSha,
    normalized_content_sha256: normalizedContentSha,
    build_source: {git_sha: gitSha, node_version: nodeVer, moon_version: moonVer, platform: process.platform, arch: process.arch, profile: 'js-release'},
    file_count: sortedEntries.length,
    files: sortedEntries,
  }, null, 2) + '\n', 'utf8')

  console.log(JSON.stringify({
    ok: true,
    archive: `_build/publish/trajectlint-cli-${ver}.zip`,
    files_manifest: `_build/publish/trajectlint-cli-${ver}.files.json`,
    size_bytes: zipBytes.length,
    sha256: zipSha,
    normalized_content_sha256: normalizedContentSha,
    file_count: filesToZip.length,
    included_in_mooncakes: false,
  }, null, 2))
} finally {
  rmSync(stage, {recursive: true, force: true})
}

import {spawnSync} from 'node:child_process'
import {existsSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const bridgePath = existsSync(relBridge) ? relBridge : dbgBridge
const {audit_provenance, stream_begin, stream_feed, stream_finish} = await import(pathToFileURL(bridgePath))

// Equivalence & edge-case verification for ProvenanceStreamSession + CLI `--stream`.
const assert = (c, m) => { if (!c) { console.error('STREAM_EQUIV FAILED:', m); process.exit(1) } }

function makeLine(i, cid) {
  const s = i % 50
  const ts = d => new Date(Date.UTC(2026, 11, 29, 10, 0, s + d)).toISOString()
  return JSON.stringify({
    id: `seq_${i}`, overall_status: 'success', unresolved_items: [], referenced_call_ids: [cid],
    turns: [
      {turn_index: 1, role: 'user', timestamp: ts(0), content: '中文测试文档'},
      {
        turn_index: 2, role: 'assistant', timestamp: ts(4), content: '已完成核验。',
        citations: [{claim_id: `cl_${i}`, call_ids: [cid], role: 'supporting'}],
        tool_calls: [{
          call_id: cid, tool_name: 'http_fetch', url: `https://eq.invalid/${i}`, status: 'success',
          started_at: ts(1), finished_at: ts(2), http_status: 200,
          content: `Synthetic equivalence doc #${i} 内容包含多字节 UTF-8 字符确保跨块切分完整。`,
        }],
      },
    ],
  })
}

const dir = mkdtempSync(join(tmpdir(), 'tl-stream-eq-'))
try {
  // 1. Line 1 + Line 10000 duplicate call_id equivalence (full-batch vs stream chunk=256)
  const lines10k = []
  for (let i = 1; i <= 10000; i++) {
    lines10k.push(makeLine(i, (i === 1 || i === 10000) ? 'dup_edge_id' : `u_${i}`))
  }
  const h = stream_begin(true)
  for (let i = 0; i < lines10k.length; i += 256) {
    const err = stream_feed(h, lines10k.slice(i, i + 256).join('\n') + '\n')
    assert(err === '', `stream_feed err: ${err}`)
  }
  const sr10k = JSON.parse(stream_finish(h))
  assert(sr10k.verdict === 'HOLD', '10k dup must HOLD')
  assert(sr10k.total_trajectories === 10000, '10k total_trajectories')
  assert(sr10k.provenance.verified_citations === 9998, `expected 9998 verified, got ${sr10k.provenance.verified_citations}`)
  assert(sr10k.provenance.unverifiable_citations === 2, `expected 2 unverifiable, got ${sr10k.provenance.unverifiable_citations}`)
  assert(sr10k.findings.some(f => f.rule_id === 'R02-DUP-CALL-ID'), 'must emit R02-DUP-CALL-ID')

  // 2. CLI --stream: BOM + CRLF + multi-byte UTF-8 + missing trailing newline + stdin
  const bomCrlfFile = join(dir, 'bom_crlf.jsonl')
  const sample = `${makeLine(1, 'c1')}\r\n${makeLine(2, 'c2')}` // no trailing newline
  writeFileSync(bomCrlfFile, Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(sample, 'utf8')]))
  const fullRef = JSON.parse(audit_provenance(sample.replace(/\r\n/g, '\n'), true))
  const cliFile = spawnSync(process.execPath, ['cli.mjs', '--stream', '--provenance-strict', bomCrlfFile], {encoding: 'utf8'})
  assert(cliFile.status === 0, `cli --stream file exit=${cliFile.status}: ${cliFile.stderr}`)
  const cliRep = JSON.parse(cliFile.stdout)
  assert(cliRep.verdict === fullRef.verdict && cliRep.provenance.verified_citations === fullRef.provenance.verified_citations, 'BOM+CRLF+no-NL mismatch')

  // 3. CLI --stream via stdin `-`
  const cliStdin = spawnSync(process.execPath, ['cli.mjs', '--stream', '--provenance-strict', '-'], {input: sample, encoding: 'utf8'})
  assert(cliStdin.status === 0 && JSON.parse(cliStdin.stdout).provenance.verified_citations === 2, 'stdin --stream failed')

  // 4. Invalid UTF-8 bytes -> exit 2
  const badUtf8 = join(dir, 'bad.jsonl')
  writeFileSync(badUtf8, Buffer.from([0xff, 0xfe, 0x0a]))
  const cliBad = spawnSync(process.execPath, ['cli.mjs', '--stream', '--provenance-strict', badUtf8], {encoding: 'utf8'})
  assert(cliBad.status === 2, `invalid UTF-8 must exit 2, got ${cliBad.status}`)

  // 5. Split multi-byte UTF-8 directly inside a JSONL stream chunk boundary via Node feed
  const h2 = stream_begin(true)
  const chars = [...sample]
  for (let i = 0; i < chars.length; i += 17) {
    assert(stream_feed(h2, chars.slice(i, i + 17).join('')) === '', 'tiny char chunk failed')
  }
  const tinyRep = JSON.parse(stream_finish(h2))
  assert(tinyRep.verdict === 'GO' && tinyRep.provenance.verified_citations === 2, 'char-split stream failed')

  console.log(JSON.stringify({
    ok: true,
    checks_passed: 5,
    dup_1_and_10000: {verdict: sr10k.verdict, verified: sr10k.provenance.verified_citations, unverifiable: sr10k.provenance.unverifiable_citations},
  }))
} finally {
  rmSync(dir, {recursive: true, force: true})
}

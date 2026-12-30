// Read only. A simulated GO must never turn the process exit status into success.
import {readFileSync, openSync, closeSync, readSync} from 'node:fs'
import {createAudit} from './engine.mjs'
try {
  if (process.argv.length !== 3 || Number(process.versions.node.split('.')[0]) < 22) throw Error()
  const fd = openSync(process.argv[2], 'r')
  const buf = Buffer.alloc(2097153)
  let used = 0
  try {
    while (used < buf.length) {
      const n = readSync(fd,buf,used,buf.length-used,null)
      if (!n) break
      used += n
    }
  } finally { closeSync(fd) }
  if (used === buf.length) throw Error()
  const text = new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(buf.subarray(0,used))
  const html = readFileSync(new URL('TrajectLint.html',import.meta.url),'utf8')
  const wasm = Buffer.from(html.match(/atob\('([A-Za-z0-9+/=]+)'\)/)[1],'base64')
  const replay = createAudit(wasm).replay(text)
  const original = replay.policies[0].verdict
  console.log(JSON.stringify({simulation_only:true,original_verdict:original,...replay}))
  process.exitCode = original === 'GO' ? 0 : 1
} catch {
  console.error(JSON.stringify({error:'Cannot replay. Use Node 22+ and node wait.mjs FILE (UTF-8 JSONL, <=2 MiB, <=1000 records, <=256 KiB/line).'}))
  process.exitCode = 2
}

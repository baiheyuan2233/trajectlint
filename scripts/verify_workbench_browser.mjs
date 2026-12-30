// Zero-dependency real Chrome/Chromium/Edge CDP regression test for the
// offline 5-tab WasmGC workbench. Uses Node 24 built-in WebSocket + fetch.
import assert from 'node:assert/strict'
import {spawn} from 'node:child_process'
import {existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {example} from './lab/engine.mjs'

function findBrowser() {
  const envPath = process.env.CHROME_PATH
  if (envPath && existsSync(envPath)) return envPath
  const candidates = process.platform === 'win32'
    ? [
        'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
        'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
        `${process.env.LOCALAPPDATA}\\Google\\Chrome\\Application\\chrome.exe`,
        'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
        'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
      ]
    : process.platform === 'darwin'
    ? ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium']
    : ['/usr/bin/google-chrome', '/usr/bin/chromium-browser', '/usr/bin/chromium']
  return candidates.find(p => p && existsSync(p)) || null
}

const browserBin = findBrowser()
if (!browserBin) {
  console.error('No Chrome/Chromium/Edge binary found; cannot run browser regression')
  process.exit(1)
}

const tmpDir = mkdtempSync(join(tmpdir(), 'tl-cdp-'))
const userDir = join(tmpDir, 'profile')
const dlDir = join(tmpDir, 'downloads')
const twoRowFile = join(tmpDir, 'two_rows.jsonl')
const badFile = join(tmpDir, 'invalid.jsonl')

const goodRow = JSON.parse(example(5000))
goodRow.id = 'row_one_ok'
goodRow.referenced_call_ids = ['ok_s', 'ok_p']
goodRow.turns[1].citations[0].call_ids = ['ok_s']
goodRow.turns[1].citations[1].call_ids = ['ok_p']
goodRow.turns[1].tool_calls[0].call_id = 'ok_s'
goodRow.turns[1].tool_calls[1].call_id = 'ok_p'
const badRow = JSON.parse(example(9000))
badRow.id = 'row_two_late'
badRow.referenced_call_ids = ['bad_s', 'bad_p']
badRow.turns[1].citations[0].call_ids = ['bad_s']
badRow.turns[1].citations[1].call_ids = ['bad_p']
badRow.turns[1].tool_calls[0].call_id = 'bad_s'
badRow.turns[1].tool_calls[1].call_id = 'bad_p'
writeFileSync(twoRowFile, JSON.stringify(goodRow) + '\n' + JSON.stringify(badRow) + '\n', 'utf8')
writeFileSync(badFile, '{"bad":true}\n', 'utf8')

const proc = spawn(browserBin, [
  '--headless=new',
  '--disable-gpu',
  '--no-sandbox',
  '--disable-extensions',
  '--remote-debugging-port=0',
  `--user-data-dir=${userDir}`,
  'about:blank',
], {stdio: ['ignore', 'ignore', 'pipe']})

let stderrBuf = ''
const port = await new Promise((res, rej) => {
  const timer = setTimeout(() => rej(new Error('CDP port timeout: ' + stderrBuf)), 15000)
  proc.stderr.on('data', chunk => {
    stderrBuf += chunk.toString('utf8')
    const m = stderrBuf.match(/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//)
    if (m) {
      clearTimeout(timer)
      res(Number(m[1]))
    }
  })
  proc.on('exit', code => {
    clearTimeout(timer)
    rej(new Error(`browser exited early (${code}): ${stderrBuf}`))
  })
})

const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
const pageTarget = targets.find(t => t.type === 'page') || targets[0]
const ws = new WebSocket(pageTarget.webSocketDebuggerUrl)
await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej })

let seq = 0
const pending = new Map()
const pageErrors = []
const externalRequests = []

ws.onmessage = ev => {
  const msg = JSON.parse(ev.data)
  if (msg.id && pending.has(msg.id)) {
    const {res, rej} = pending.get(msg.id)
    pending.delete(msg.id)
    if (msg.error) rej(new Error(JSON.stringify(msg.error)))
    else res(msg.result)
    return
  }
  if (msg.method === 'Runtime.exceptionThrown') pageErrors.push(msg.params.exceptionDetails?.text || 'exception')
  if (msg.method === 'Network.requestWillBeSent') {
    const url = msg.params.request?.url || ''
    if (/^https?:\/\//i.test(url)) externalRequests.push(url)
  }
}

const send = (method, params = {}) => new Promise((res, rej) => {
  const id = ++seq
  pending.set(id, {res, rej})
  ws.send(JSON.stringify({id, method, params}))
})

const evalJs = async expression => {
  const r = await send('Runtime.evaluate', {expression, awaitPromise: true, returnByValue: true})
  if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails))
  return r.result?.value
}

const waitFor = async (expr, label, ms = 10000) => {
  const start = Date.now()
  while (Date.now() - start < ms) {
    if (await evalJs(`Boolean(${expr})`)) return
    await new Promise(r => setTimeout(r, 80))
  }
  throw new Error(`timeout waiting for ${label}`)
}

async function uploadViaFileInput(filePath) {
  const bytes = Array.from(readFileSync(resolve(filePath)))
  const baseName = filePath.split(/[/\\]/).pop()
  await evalJs(`(() => {
    const dt = new DataTransfer()
    dt.items.add(new File([new Uint8Array(${JSON.stringify(bytes)})], ${JSON.stringify(baseName)}, {type: 'application/json'}))
    const drop = document.getElementById('drop')
    drop.dispatchEvent(new DragEvent('drop', {bubbles: true, cancelable: true, dataTransfer: dt}))
  })()`)
}

async function captureExportJson() {
  // Capture blob JSON written by download() via temporary hook (without touching HTML file)
  return await evalJs(`new Promise(res => {
    const orig = URL.createObjectURL
    URL.createObjectURL = blob => {
      blob.text().then(t => { URL.createObjectURL = orig; res(JSON.parse(t)) })
      return 'blob:captured'
    }
    document.getElementById('wbExport').click()
  })`)
}

try {
  await send('Page.enable')
  await send('Runtime.enable')
  await send('DOM.enable')
  await send('Network.enable')
  await send('Browser.setDownloadBehavior', {behavior: 'allow', downloadPath: dlDir})

  const htmlUrl = pathToFileURL(resolve('_build/lab/TrajectLint.html')).href
  await send('Page.navigate', {url: htmlUrl})
  await waitFor("document.getElementById('app') && !document.getElementById('app').hidden", 'app boot')

  // 1. Initial sync matches Order Demo (NOT complex_retry_43!)
  const initExp = await captureExportJson()
  assert.equal(initExp.label, 'order_demo')
  assert.equal(initExp.strict_audit.total_calls, 2)

  // 2. Upload future_evidence_fixed.jsonl -> GO & exported JSON matches GO / 2 calls
  await evalJs("document.getElementById('fileMode').click()")
  await waitFor("document.getElementById('wbExport').disabled === true", 'export disabled after fileMode')
  await uploadViaFileInput('examples/future_evidence_fixed.jsonl')
  await waitFor("document.querySelector('#result .verdict')?.textContent === 'GO'", 'GO verdict')
  await waitFor("document.getElementById('wbExport').disabled === false", 'export enabled after upload')
  const fixedExp = await captureExportJson()
  assert.equal(fixedExp.source, 'local_file')
  assert.equal(fixedExp.strict_audit.verdict, 'GO')
  assert.equal(fixedExp.strict_audit.total_calls, 2)
  assert(!JSON.stringify(fixedExp).includes('future_evidence_fixed.jsonl'))
  assert(!JSON.stringify(fixedExp).includes('docs.invalid'))

  // 3. Reset disables export and clears state
  await evalJs("document.getElementById('reset').click()")
  assert.equal(await evalJs("document.getElementById('wbExport').disabled"), true)

  // 4. Invalid file shows ERR and keeps export disabled
  await uploadViaFileInput(badFile)
  await waitFor("document.getElementById('result').dataset.tone === 'ERR'", 'ERR tone')
  assert.equal(await evalJs("document.getElementById('wbExport').disabled"), true)

  // 5. Two-row file (row 1 GO, row 2 HOLD) -> row selector has 2 options & root click selects row 2
  await uploadViaFileInput(twoRowFile)
  await waitFor("document.querySelector('#result .verdict')?.textContent === 'HOLD'", '2-row HOLD')
  await waitFor("document.getElementById('wbRowSelect').options.length === 2", '2-row selector')
  const twoExp = await captureExportJson()
  assert.equal(twoExp.strict_audit.total_trajectories, 2)
  assert.equal(twoExp.selected_row, 2)

  // 6. Stress minimizer -> switch to order clears stale 1003 -> 2
  await evalJs("document.getElementById('lab').click()")
  await evalJs("document.querySelector('[data-sample=\"stress\"]').click()")
  await evalJs("document.querySelector('[data-tab=\"minimizer\"]').click()")
  await evalJs("document.getElementById('wbRunMin').click()")
  await waitFor("document.getElementById('wbMinResult').innerText.includes('1003 → 2')", 'stress minimizer output')
  await evalJs("document.querySelector('[data-sample=\"order\"]').click()")
  const afterSwitchText = await evalJs("document.getElementById('wbMinResult').innerText")
  assert(!afterSwitchText.includes('1003 → 2'), `stale minimizer text remained: ${afterSwitchText}`)
  const orderExp = await captureExportJson()
  assert.equal(orderExp.label, 'order_demo')
  assert.equal(orderExp.strict_audit.total_calls, 2)

  // 7. Mobile viewport check (390x844)
  await send('Emulation.setDeviceMetricsOverride', {width: 390, height: 844, deviceScaleFactor: 2, mobile: true})
  await evalJs("document.querySelector('[data-tab=\"overview\"]').click()")
  assert.equal(pageErrors.length, 0, `page errors: ${pageErrors.join('; ')}`)
  assert.equal(externalRequests.length, 0, `external requests detected: ${externalRequests.join(', ')}`)

  console.log(JSON.stringify({
    ok: true,
    browser: browserBin.split(/[/\\]/).pop(),
    page_errors: pageErrors.length,
    external_requests: externalRequests.length,
    checks: ['initial_sync', 'upload_go_export', 'reset_disables_export', 'invalid_disables_export', 'two_row_select', 'switch_clears_minimizer', 'mobile_390x844'],
  }))
} finally {
  try { ws.close() } catch {}
  try { proc.kill('SIGKILL') } catch {}
  await new Promise(r => { proc.once('exit', r); setTimeout(r, 1500) })
  try { rmSync(tmpDir, {recursive: true, force: true}) } catch {}
}

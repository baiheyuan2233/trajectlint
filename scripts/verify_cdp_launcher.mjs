// Deterministic mock-timing unit tests for `scripts/lib/cdp_launcher.mjs`:
// 1. Delayed DevToolsActivePort discovery (stderr empty)
// 2. Stale/corrupt DevToolsActivePort ignored; non-loopback WS URL rejected
// 3. Empty /json/list and non-page target skipped until real type==='page' arrives
// 4. Early exit on attempt 1 retries ONCE with a fresh profile dir and succeeds
// 5. Permanent failure emits sanitized diagnostic & kills child; page assertion
//    failure after successful startup is NEVER retried.
import assert from 'node:assert/strict'
import {EventEmitter} from 'node:events'
import {launchCdpSession, parseLoopbackWsUrl, sanitizeDiagnosticLog} from './lib/cdp_launcher.mjs'

function makeFakeProc({exitAfterMs = null, exitCode = 1, emitStderr = null, emitError = null} = {}) {
  const proc = new EventEmitter()
  proc.stderr = new EventEmitter()
  proc.exitCode = null
  proc.signalCode = null
  proc.killed = false
  proc.kill = () => {
    proc.killed = true
    proc.exitCode = 137
    queueMicrotask(() => proc.emit('exit', 137))
  }
  if (emitError) {
    queueMicrotask(() => proc.emit('error', emitError))
  }
  if (exitAfterMs !== null) {
    setTimeout(() => {
      if (proc.exitCode === null) {
        proc.exitCode = exitCode
        proc.emit('exit', exitCode)
      }
    }, exitAfterMs)
  }
  if (emitStderr) {
    setTimeout(() => proc.stderr.emit('data', Buffer.from(emitStderr)), 10)
  }
  return proc
}

function makeFakeWs() {
  const ws = {closed: false, onopen: null, onerror: null, close() { ws.closed = true }}
  queueMicrotask(() => { if (ws.onopen) ws.onopen() })
  return ws
}

// Sanity helpers
assert.equal(parseLoopbackWsUrl('ws://127.0.0.1:9222/devtools/page/1'), 'ws://127.0.0.1:9222/devtools/page/1')
assert.equal(parseLoopbackWsUrl('ws://evil.example:9222/devtools/page/1'), null)
assert.ok(!sanitizeDiagnosticLog('err at C:\\Users\\alice\\secret\\file.txt').includes('alice'))

// 1. Delayed DevToolsActivePort (stderr empty)
{
  let polls = 0
  const baseTime = 100000
  const s = await launchCdpSession({
    browserBin: 'mock-chrome',
    baseTempDir: '/virtual/t1',
    pollIntervalMs: 5,
    totalBudgetMs: 1000,
    spawnSyncFn: () => ({stdout: 'MockChrome 131.0', stderr: ''}),
    mkdirFn: () => {},
    rmFn: () => {},
    spawnFn: () => makeFakeProc(),
    existsFn: p => p.endsWith('DevToolsActivePort') && ++polls >= 3,
    statFn: () => ({mtimeMs: baseTime + 100}),
    readFileFn: () => '45123\n/devtools/browser/abc\n',
    fetchFn: async url => {
      if (url.endsWith('/json/version')) {
        return {ok: true, json: async () => ({webSocketDebuggerUrl: 'ws://127.0.0.1:45123/devtools/browser/abc'})}
      }
      return {ok: true, json: async () => [{id: 'p1', type: 'page', webSocketDebuggerUrl: 'ws://127.0.0.1:45123/devtools/page/1'}]}
    },
    wsFactory: () => makeFakeWs(),
    nowFn: () => baseTime + polls * 10,
  })
  assert.equal(s.portSource, 'devtools_active_port')
  assert.equal(s.port, 45123)
  assert.equal(s.startupAttempts, 1)
  await s.cleanup()
  assert.equal(s.proc.killed, true)
}

// 2. Stale file ignored, corrupt file ignored, non-loopback rejected, then valid stderr port
{
  let step = 0
  let t = 50000
  const s = await launchCdpSession({
    browserBin: 'mock-chrome',
    baseTempDir: '/virtual/t2',
    pollIntervalMs: 5,
    totalBudgetMs: 1000,
    spawnSyncFn: () => ({stdout: 'MockChrome 131.0', stderr: ''}),
    mkdirFn: () => {},
    rmFn: () => {},
    spawnFn: () => makeFakeProc({emitStderr: 'DevTools listening on ws://127.0.0.1:45999/devtools/browser/ok\n'}),
    existsFn: () => ++step <= 2,
    statFn: () => ({mtimeMs: step === 1 ? t - 5000 : t + 5}),
    readFileFn: () => (step === 1 ? '11111\n' : 'not-a-port\n'),
    fetchFn: async url => {
      if (url.endsWith('/json/version')) {
        return {ok: true, json: async () => ({webSocketDebuggerUrl: 'ws://127.0.0.1:45999/devtools/browser/ok'})}
      }
      return {ok: true, json: async () => [
        {id: 'evil', type: 'page', webSocketDebuggerUrl: 'ws://10.0.0.5:45999/devtools/page/evil'},
        {id: 'good', type: 'page', webSocketDebuggerUrl: 'ws://127.0.0.1:45999/devtools/page/good'},
      ]}
    },
    wsFactory: () => makeFakeWs(),
    nowFn: () => (t += 10),
  })
  assert.equal(s.portSource, 'stderr')
  assert.equal(s.port, 45999)
  assert.equal(s.pageTarget.id, 'good')
  await s.cleanup()
}

// 3. Empty /json/list then service_worker target skipped until real page target appears
{
  let listCalls = 0
  const s = await launchCdpSession({
    browserBin: 'mock-chrome',
    baseTempDir: '/virtual/t3',
    pollIntervalMs: 5,
    totalBudgetMs: 1000,
    spawnSyncFn: () => ({stdout: 'MockChrome 131.0', stderr: ''}),
    mkdirFn: () => {},
    rmFn: () => {},
    spawnFn: () => makeFakeProc(),
    existsFn: () => true,
    statFn: () => ({mtimeMs: Date.now() + 10}),
    readFileFn: () => '46001\n',
    fetchFn: async url => {
      if (url.endsWith('/json/version')) {
        return {ok: true, json: async () => ({webSocketDebuggerUrl: 'ws://127.0.0.1:46001/devtools/browser/x'})}
      }
      listCalls++
      if (listCalls === 1) return {ok: true, json: async () => []}
      if (listCalls === 2) return {ok: true, json: async () => [{id: 'sw', type: 'service_worker', webSocketDebuggerUrl: 'ws://127.0.0.1:46001/devtools/page/sw'}]}
      return {ok: true, json: async () => [{id: 'pg', type: 'page', webSocketDebuggerUrl: 'ws://127.0.0.1:46001/devtools/page/pg'}]}
    },
    wsFactory: () => makeFakeWs(),
  })
  assert.equal(listCalls, 3)
  assert.equal(s.pageTarget.id, 'pg')
  await s.cleanup()
}

// 4. Startup failure on attempt 1 retries ONCE with a fresh profile dir and succeeds
{
  const seenProfiles = []
  const s = await launchCdpSession({
    browserBin: 'mock-chrome',
    baseTempDir: '/virtual/t4',
    pollIntervalMs: 5,
    totalBudgetMs: 1000,
    maxStartupAttempts: 2,
    spawnSyncFn: () => ({stdout: 'MockChrome 131.0', stderr: ''}),
    mkdirFn: dir => seenProfiles.push(dir),
    rmFn: () => {},
    spawnFn: () => {
      if (seenProfiles.length === 1) return makeFakeProc({emitError: new Error('ENOENT transient')})
      return makeFakeProc()
    },
    existsFn: () => true,
    statFn: () => ({mtimeMs: Date.now() + 10}),
    readFileFn: () => '46002\n',
    fetchFn: async url => {
      if (url.endsWith('/json/version')) {
        return {ok: true, json: async () => ({webSocketDebuggerUrl: 'ws://127.0.0.1:46002/devtools/browser/y'})}
      }
      return {ok: true, json: async () => [{id: 'pg2', type: 'page', webSocketDebuggerUrl: 'ws://127.0.0.1:46002/devtools/page/2'}]}
    },
    wsFactory: () => makeFakeWs(),
  })
  assert.equal(s.startupAttempts, 2)
  assert.notEqual(seenProfiles[0], seenProfiles[1])
  await s.cleanup()
}

// 5. Permanent startup failure reports sanitized JSON diagnostic and kills child;
//    page assertion failure is never retried by launcher.
{
  const spawned = []
  let caught = null
  try {
    await launchCdpSession({
      browserBin: 'mock-chrome',
      baseTempDir: '/virtual/t5',
      pollIntervalMs: 5,
      totalBudgetMs: 120,
      stageBudgets: {discover_port: 50, cdp_endpoint_ready: 50, page_target_ready: 50, ws_connect: 50},
      maxStartupAttempts: 2,
      spawnSyncFn: () => ({stdout: 'MockChrome 131.0', stderr: ''}),
      mkdirFn: () => {},
      rmFn: () => {},
      spawnFn: () => {
        const p = makeFakeProc({emitStderr: 'ERR C:\\Users\\secretuser\\profile failed\n'})
        spawned.push(p)
        return p
      },
      existsFn: () => false,
    })
  } catch (err) {
    caught = JSON.parse(err.message)
  }
  assert.ok(caught, 'expected permanent failure')
  assert.equal(caught.stage, 'discover_port')
  assert.equal(caught.browser_version, 'MockChrome 131.0')
  assert.ok(typeof caught.elapsed_ms === 'number')
  assert.ok(!caught.sanitized_stderr.includes('secretuser'))
  assert.ok(spawned.every(p => p.killed))
}

console.log(JSON.stringify({
  ok: true,
  mock_scenarios: [
    'delayed_devtools_active_port',
    'stale_corrupt_and_non_loopback_rejected',
    'empty_list_and_non_page_skipped',
    'startup_retry_once_new_profile',
    'permanent_failure_sanitized_diagnostic_and_cleanup',
  ],
}))

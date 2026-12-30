// Staged, loopback-only headless Chrome/Chromium/Edge CDP session launcher.
// Primary port discovery: fresh `<user-data-dir>/DevToolsActivePort` file.
// Secondary fallback: loopback `DevTools listening on ws://...` line on stderr.
// Retries ONLY during startup with a brand-new profile directory (max 2 attempts).
// Callers MUST NOT retry page assertions on failure.
import {spawn, spawnSync} from 'node:child_process'
import {existsSync, mkdirSync, readFileSync, rmSync, statSync} from 'node:fs'
import {join} from 'node:path'

const LOOPBACK_HOSTS = new Set(['127.0.0.1', 'localhost', '[::1]', '::1'])
const DEFAULT_TOTAL_BUDGET_MS = 45000
const DEFAULT_STAGE_BUDGETS = {
  discover_port: 25000,
  cdp_endpoint_ready: 10000,
  page_target_ready: 10000,
  ws_connect: 5000,
}

export function isLoopbackHost(host) {
  return typeof host === 'string' && LOOPBACK_HOSTS.has(host.toLowerCase())
}

export function parseLoopbackWsUrl(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl.startsWith('ws://')) return null
  try {
    const u = new URL(rawUrl)
    if (u.protocol !== 'ws:' || !isLoopbackHost(u.hostname)) return null
    const port = Number(u.port)
    if (!Number.isInteger(port) || port < 1 || port > 65535) return null
    return u.href
  } catch {
    return null
  }
}

export function sanitizeDiagnosticLog(text, maxLen = 1500) {
  if (!text) return ''
  let s = String(text)
    .replace(/[A-Za-z]:\\[^\s"'`<>|;]+/g, '<PATH>')
    .replace(/\/(?:Users|home|tmp|var\/folders|root)\/[^\s"'`<>|;]+/g, '<PATH>')
    .replace(/\r/g, '')
  if (s.length > maxLen) s = '...(truncated)...\n' + s.slice(-maxLen)
  return s.trim()
}

export function detectBrowserVersion(browserBin, spawnSyncFn = spawnSync) {
  try {
    const r = spawnSyncFn(browserBin, ['--version'], {
      encoding: 'utf8',
      timeout: 3000,
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    const out = `${r.stdout || ''} ${r.stderr || ''}`.trim().split(/\r?\n/)[0]
    return out ? sanitizeDiagnosticLog(out, 120) : 'unknown'
  } catch {
    return 'unknown'
  }
}

function parseDevToolsActivePort(raw) {
  if (typeof raw !== 'string') return null
  const firstLine = raw.split(/\r?\n/)[0]?.trim()
  if (!firstLine || !/^\d+$/.test(firstLine)) return null
  const port = Number(firstLine)
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null
  return port
}

function parseStderrPort(stderrBuf) {
  const m = stderrBuf.match(/DevTools listening on ws:\/\/(127\.0\.0\.1|localhost|\[::1\]):(\d+)\//i)
  if (!m) return null
  const port = Number(m[2])
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null
  return port
}

function defaultSleep(ms) {
  return new Promise(r => setTimeout(r, ms))
}

async function waitForExit(proc, timeoutMs = 1500) {
  if (!proc || proc.exitCode !== null || proc.signalCode !== null) return
  await new Promise(resolve => {
    const t = setTimeout(resolve, timeoutMs)
    proc.once('exit', () => {
      clearTimeout(t)
      resolve()
    })
  })
}

async function terminateProcess(proc) {
  if (!proc) return
  try {
    if (proc.exitCode === null && proc.signalCode === null) {
      proc.kill('SIGKILL')
    }
  } catch {}
  await waitForExit(proc, 1500)
}

function makeBrowserArgs(profileDir) {
  return [
    '--headless=new',
    '--disable-gpu',
    '--no-sandbox',
    '--disable-extensions',
    '--disable-dev-shm-usage',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-background-networking',
    '--remote-debugging-address=127.0.0.1',
    '--remote-debugging-port=0',
    `--user-data-dir=${profileDir}`,
    'about:blank',
  ]
}

async function launchSingleAttempt({
  browserBin,
  profileDir,
  attempt,
  browserVersion,
  totalDeadline,
  stageBudgets,
  pollIntervalMs,
  spawnFn,
  fetchFn,
  wsFactory,
  existsFn,
  statFn,
  readFileFn,
  rmFn,
  mkdirFn,
  sleepFn,
  nowFn,
}) {
  const attemptStart = nowFn()
  let stage = 'spawn_process'
  let portSource = null
  let proc = null
  let ws = null
  let stderrBuf = ''
  let spawnErr = null
  let exited = false
  let exitCode = null

  const remaining = () => Math.max(0, totalDeadline - nowFn())
  const stageDeadline = key => Math.min(totalDeadline, nowFn() + (stageBudgets[key] ?? DEFAULT_STAGE_BUDGETS[key]))

  const makeFailure = reason => {
    const err = new Error(JSON.stringify({
      event: 'cdp_startup_failure',
      stage,
      attempt,
      elapsed_ms: nowFn() - attemptStart,
      browser_version: browserVersion,
      port_source: portSource,
      reason: sanitizeDiagnosticLog(reason, 400),
      sanitized_stderr: sanitizeDiagnosticLog(stderrBuf, 1000),
    }))
    err.cdpDiagnostic = {stage, attempt, elapsed_ms: nowFn() - attemptStart, browser_version: browserVersion, port_source: portSource, reason}
    return err
  }

  const assertAlive = () => {
    if (spawnErr) throw makeFailure(`spawn_error: ${spawnErr.message || spawnErr}`)
    if (exited) throw makeFailure(`browser_exited_early: code=${exitCode}`)
  }

  try {
    mkdirFn(profileDir, {recursive: true})
    const activePortFile = join(profileDir, 'DevToolsActivePort')
    if (existsFn(activePortFile)) {
      try { rmFn(activePortFile, {force: true}) } catch {}
    }

    const spawnStartMs = nowFn()
    proc = spawnFn(browserBin, makeBrowserArgs(profileDir), {stdio: ['ignore', 'ignore', 'pipe']})
    proc.on('error', e => { spawnErr = e })
    proc.on('exit', code => {
      exited = true
      exitCode = code
    })
    if (proc.stderr) {
      proc.stderr.on('data', chunk => {
        if (stderrBuf.length < 16384) stderrBuf += chunk.toString('utf8')
      })
    }

    // Stage 2: discover loopback debugging port (DevToolsActivePort primary, stderr secondary)
    stage = 'discover_port'
    const portLimit = stageDeadline('discover_port')
    let port = null
    while (nowFn() < portLimit) {
      assertAlive()
      if (existsFn(activePortFile)) {
        try {
          const st = statFn(activePortFile)
          // Ignore stale DevToolsActivePort written before this attempt started
          if (st && st.mtimeMs >= spawnStartMs - 50) {
            const parsed = parseDevToolsActivePort(readFileFn(activePortFile, 'utf8'))
            if (parsed !== null) {
              port = parsed
              portSource = 'devtools_active_port'
              break
            }
          }
        } catch {}
      }
      const fromStderr = parseStderrPort(stderrBuf)
      if (fromStderr !== null) {
        port = fromStderr
        portSource = 'stderr'
        break
      }
      await sleepFn(pollIntervalMs)
    }
    assertAlive()
    if (port === null) {
      throw makeFailure('timed_out_waiting_for_devtools_port')
    }

    // Stage 3: verify /json/version responds with loopback WebSocket URL
    stage = 'cdp_endpoint_ready'
    const epLimit = stageDeadline('cdp_endpoint_ready')
    let endpointOk = false
    while (nowFn() < epLimit) {
      assertAlive()
      try {
        const resp = await fetchFn(`http://127.0.0.1:${port}/json/version`)
        if (resp && resp.ok) {
          const verJson = await resp.json()
          const wsUrl = parseLoopbackWsUrl(verJson?.webSocketDebuggerUrl)
          if (wsUrl) {
            endpointOk = true
            break
          }
        }
      } catch {}
      await sleepFn(pollIntervalMs)
    }
    assertAlive()
    if (!endpointOk) {
      throw makeFailure('timed_out_waiting_for_cdp_json_version')
    }

    // Stage 4: verify /json/list contains a real type==='page' target with loopback WS URL
    stage = 'page_target_ready'
    const tgtLimit = stageDeadline('page_target_ready')
    let pageTarget = null
    while (nowFn() < tgtLimit) {
      assertAlive()
      try {
        const resp = await fetchFn(`http://127.0.0.1:${port}/json/list`)
        if (resp && resp.ok) {
          const list = await resp.json()
          if (Array.isArray(list) && list.length > 0) {
            const candidate = list.find(t => t && t.type === 'page' && parseLoopbackWsUrl(t.webSocketDebuggerUrl))
            if (candidate) {
              pageTarget = {
                ...candidate,
                webSocketDebuggerUrl: parseLoopbackWsUrl(candidate.webSocketDebuggerUrl),
              }
              break
            }
          }
        }
      } catch {}
      await sleepFn(pollIntervalMs)
    }
    assertAlive()
    if (!pageTarget) {
      throw makeFailure('timed_out_waiting_for_page_target')
    }

    // Stage 5: connect WebSocket with bounded timeout
    stage = 'ws_connect'
    const wsBudget = Math.max(500, Math.min(stageBudgets.ws_connect ?? DEFAULT_STAGE_BUDGETS.ws_connect, remaining()))
    ws = wsFactory(pageTarget.webSocketDebuggerUrl)
    await new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error('ws_open_timeout')), wsBudget)
      ws.onopen = () => {
        clearTimeout(t)
        resolve()
      }
      ws.onerror = ev => {
        clearTimeout(t)
        reject(new Error(ev?.message || 'ws_open_error'))
      }
    })

    const cleanup = async () => {
      try { if (ws) ws.close() } catch {}
      await terminateProcess(proc)
    }

    return {
      proc,
      ws,
      port,
      pageTarget,
      portSource,
      browserVersion,
      startupAttempts: attempt,
      startupElapsedMs: nowFn() - attemptStart,
      cleanup,
    }
  } catch (err) {
    try { if (ws) ws.close() } catch {}
    await terminateProcess(proc)
    if (err && err.cdpDiagnostic) throw err
    throw makeFailure(err?.message || String(err))
  }
}

export async function launchCdpSession({
  browserBin,
  baseTempDir,
  totalBudgetMs = DEFAULT_TOTAL_BUDGET_MS,
  stageBudgets = DEFAULT_STAGE_BUDGETS,
  maxStartupAttempts = 2,
  pollIntervalMs = 100,
  spawnFn = spawn,
  spawnSyncFn = spawnSync,
  fetchFn = fetch,
  wsFactory = url => new WebSocket(url),
  existsFn = existsSync,
  statFn = statSync,
  readFileFn = readFileSync,
  rmFn = rmSync,
  mkdirFn = mkdirSync,
  sleepFn = defaultSleep,
  nowFn = () => Date.now(),
}) {
  if (!browserBin) throw new Error('browserBin is required')
  if (!baseTempDir) throw new Error('baseTempDir is required')
  const browserVersion = detectBrowserVersion(browserBin, spawnSyncFn)
  const overallStart = nowFn()
  const totalDeadline = overallStart + totalBudgetMs
  const mergedBudgets = {...DEFAULT_STAGE_BUDGETS, ...stageBudgets}
  let lastErr = null

  for (let attempt = 1; attempt <= maxStartupAttempts; attempt++) {
    if (attempt > 1 && nowFn() >= totalDeadline) break
    const profileDir = join(baseTempDir, `profile-attempt-${attempt}`)
    try {
      const session = await launchSingleAttempt({
        browserBin,
        profileDir,
        attempt,
        browserVersion,
        totalDeadline,
        stageBudgets: mergedBudgets,
        pollIntervalMs,
        spawnFn,
        fetchFn,
        wsFactory,
        existsFn,
        statFn,
        readFileFn,
        rmFn,
        mkdirFn,
        sleepFn,
        nowFn,
      })
      session.totalStartupElapsedMs = nowFn() - overallStart
      return session
    } catch (err) {
      lastErr = err
    }
  }
  throw lastErr || new Error('CDP startup failed')
}

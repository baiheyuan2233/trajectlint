const el = id => document.getElementById(id)
const wasmBytes = () => Uint8Array.from(atob('__BINARY__'), c => c.charCodeAt(0))
let nano = false
let mode = 'timing', engine, worker, timeout, sample, inputVersion = 0
const reasons = {
  'R08-FUTURE-EVIDENCE':'证据迟于回答交付',
  'R08-ORPHAN-ANSWER-REF':'引用指向不存在的调用',
  'R06-PII-EMAIL':'发现未处理的邮箱',
  'R06-SECRET':'发现可能的凭据',
  'R08-UNVERIFIABLE-EVIDENCE':'缺少核实该引用的必要信息'
}
const download = (value, name) => {
  const url = URL.createObjectURL(new Blob([value],{type:'application/octet-stream'}))
  const a = document.createElement('a')
  a.href = url
  a.download = name
  a.click()
  setTimeout(() => URL.revokeObjectURL(url), 15000)
}
function render(r, base, explanation) {
  const target = el('result')
  target.replaceChildren()
  function add(parent, tag, value, cls = '') {
    const child = document.createElement(tag)
    child.className = cls
    child.textContent = value
    parent.append(child)
    return child
  }
  const row = (title, value) => {
    const line = add(target,'div','','part row')
    add(line,'span',title)
    return add(line,'strong',value,'num')
  }
  target.dataset.tone = r?.verdict || 'ERR'
  add(target,'div','严格审计　/　R00 – R08','eyebrow')
  if (!r) {
    add(target,'p',explanation)
    return
  }
  add(target,'div',r.verdict,'verdict')
  add(target,'div',explanation,'summary')
  if (base) row('基础审计 · R00 – R07',base.verdict).className = 'pill'
  if (base) target.querySelector('.pill').dataset.tone = base.verdict
  if (!base) row('轨迹数 / 调用数',r.total_trajectories+' / '+r.total_calls)
  const p = r.provenance
  row('已验证引用 / 全部引用',p.verified_citations+' / '+p.total_citations)
  if (!base) row('失败 / 无法验证',p.failed_citations+' / '+p.unverifiable_citations)
  const list = add(target,'div','','grow')
  list.id = 'findings'
  for (const f of r.findings.slice(0,50)) {
    const item = add(list,'div','','part')
    if (reasons[f.rule_id]) add(item,'div',reasons[f.rule_id])
    add(item,'code',f.severity+' · '+f.rule_id)
    add(item,'small',(base ? '' : f.trajectory_ref+' · ')+f.location)
  }
  if (r.findings.length > 50 || r.truncated_findings) add(list,'small','此处最多列出 50 项。引擎截断 '+(r.truncated_findings || 0)+' 项。')
  if (!r.findings.length) add(list,'small','本次检查未报告问题。','part')
  add(target,'button','下载审计报告 JSON').onclick = () => download(JSON.stringify(r,null,2),'trajectlint-report.json')
}
// WAIT_PANEL
function update() {
  const at = el('at').valueAsNumber
  sample = example(at,mode,nano)
  const report = engine.strict(sample)
  const base = engine.base(sample)
  el('question').textContent = JSON.parse(sample).turns[0].content
  el('seconds').textContent = nano ? '6.000000001 s' : (at/1000).toFixed(1)+' s'
  el('timeline').setAttribute('aria-label','库存 2.5 秒交付，价格 '+(nano ? '6.000000001' : at/1000)+' 秒交付，回答在 6 秒。')
  el('dot').style.left = at/100+'%'
  el('lag').style.width = (at-3500)/100+'%'
  el('price').dataset.tone = el('range').dataset.tone = nano || at > 6000 ? 'HOLD' : 'GO'
  const delta = Math.abs(at-6000)/1000
  let reason = at > 6000 ? '助手报出 89 元时，距离收到价格还有 '+delta+' 秒。' :
    at === 6000 ? '价格与回答同时到达。当前规则允许交付时间等于回答时间。' :
    '助手在回答前 '+delta+' 秒就收到了价格。'
  if (nano) reason = '仅晚 1 纳秒也会被拦截。图上两点重合，原始记录保留了完整小数。'
  if (mode === 'missing') reason = '价格引用指向不存在的调用。只调整交付时间无法修复引用。'
  if (mode === 'email') reason = '用户消息保留了合成邮箱。即使时序正确，分享前仍要处理隐私。'
  render(report,base,reason)
  replayDemo(false)
  globalThis.__tlWorkbench?.loadDirect(sample, 'order_demo', 'experiment_sample')
  el('fix').textContent = mode !== 'timing' ? (mode === 'missing' ? '修正引用' : '移除邮箱') :
    (nano || at > 6000 ? '提前至 5 秒' : '推迟至 8 秒')
  for (const b of el('cases').children) b.setAttribute('aria-pressed',b.dataset.case === mode)
}
function clearFile(keepWb = false) {
  inputVersion++
  drawReplay(null)
  el('paths').replaceChildren()
  el('bars').replaceChildren()
  clearTimeout(timeout)
  worker?.terminate()
  worker = null
  el('progress').hidden = true
  el('status').textContent = ''
  render(null,null,'选择文件后，在这里查看审计结果。')
  if (!keepWb) globalThis.__tlWorkbench?.clear('已清空，请先选择文件或内置样本。')
}
function fileDone(ver, result, msg, replay, extra) {
  if (ver !== inputVersion) return
  clearFile(true)
  el('status').textContent = msg
  if (result) {
    if (replay) drawReplay(replay, "本地文件")
    render(result,null,result.verdict === 'GO' ? '通过本次严格检查。对外分享前仍需复核。' : '请先核实下列问题，再决定是否分享。')
    globalThis.__tlWorkbench?.applyFileResult({
      source: extra?.textForMin ? 'local_file' : 'local_file_stream_only',
      label: extra?.textForMin ? 'local_file' : 'local_file_stream_only',
      strict: result,
      diag: extra?.diag || null,
      policy: extra?.policy || null,
      textForMin: extra?.textForMin || null,
    })
  } else {
    el('result').dataset.tone = 'ERR'
    render(null,null,'ERR · 未生成发布结论。')
    globalThis.__tlWorkbench?.clear('输入无效或审计失败，未生成可导出的诊断结果。')
  }
}
function auditFile(file) {
  clearFile()
  const ver = ++inputVersion
  if (!file || !file.size || file.size > 16*1024*1024) return fileDone(ver,null,'请选择一个非空且不超过 16 MiB 的文件。')
  el('status').textContent = '正在本地审计…'
  el('progress').hidden = false
  el('progress').value = 0
  globalThis.__tlWorkbench?.clear('正在本地线程审计当前文件…')
  const script = new Blob(['const createAudit = ', createAudit.toString(), ';(', run.toString(), ')()'],{type:'text/javascript'})
  function run() {
    self.onmessage = async ({data}) => {
      try {
        const api = createAudit(data.bytes)
        const result = await api.read(data.file, progress => self.postMessage({version:data.version,progress}))
        let replay = null, diag = null, policy = null, textForMin = null
        if (data.file.size <= 2097152) {
          try {
            const text = new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(await data.file.arrayBuffer())
            textForMin = text
            try { replay = api.replayPartial(text) } catch {}
            try { diag = api.diagnose(text) } catch {}
            try { policy = api.comparePolicies(text) } catch {}
          } catch { /* optional analyses have tighter limits than streaming */ }
        }
        self.postMessage({version:data.version,result,replay,diag,policy,textForMin})
      } catch (e) { self.postMessage({version:data.version,line: e.message === 'line'}) }
    }
  }
  const url = URL.createObjectURL(script)
  try {
    const current = worker = new Worker(url)
    current.onmessage = ({data}) => {
      if (current !== worker || data.version !== inputVersion) return
      if ('progress' in data) el('progress').value = data.progress
      else fileDone(data.version,data.result,data.result ? (data.replay ? '已完成本地审计及下方等待模拟。' : '已完成审计，未生成模拟（上限 2 MiB、1000 条）。') : data.line ? '单行超过 256 KiB。' : '输入无法审计，请检查 UTF-8、JSONL 格式和字段类型。',data.replay,data)
    }
    current.onerror = () => { if (current === worker) fileDone(ver,null,'本地工作线程运行失败。') }
    current.postMessage({version:ver,file,bytes:wasmBytes()})
    timeout = setTimeout(() => fileDone(ver,null,'审计超时，请改用流式 CLI。'),30000)
  } catch { fileDone(ver,null,'当前浏览器不支持本地工作线程。') }
  finally { URL.revokeObjectURL(url) }
}
function select(local) {
  el("policyInputs").hidden = local
  clearFile()
  el('lab').setAttribute('aria-pressed',!local)
  el('fileMode').setAttribute('aria-pressed',local)
  el('experiment').hidden = local
  el('files').hidden = !local
  el('title').textContent = local ? '在本机检查自己的轨迹' : '助手报出价格时，真的收到结果了吗？'
  el('subtitle').textContent = local ? '只读检查，原文件保持不变。可以先用练习文件试一次。' :
    '回答固定在第 6 秒。拖动价格交付时间，对照基础审计和严格审计的结果。'
  if (!local) update()
}
try {
  engine = createAudit(wasmBytes())
  el('compare').onclick = () => {
    replayDemo(true)
    el('policy').scrollIntoView({block:'start'})
  }
  el('at').oninput = () => { nano = false; update() }
  for (const b of el('cases').children) b.onclick = () => {
    nano = false
    mode = b.dataset.case
    el('at').value = mode === 'timing' ? 8000 : 5000
    update()
  }
  el('fix').onclick = () => {
    if (mode === 'timing') el('at').value = nano || el('at').valueAsNumber > 6000 ? 5000 : 8000
    nano = false
    mode = 'timing'
    update()
  }
  el('nano').onclick = () => { nano = true; mode = 'timing'; el('at').value = 6000; update() }
  el('equal').onclick = () => { nano = false; el('at').value = 6000; update() }
  el('sample').onclick = () => download(sample+'\n','sample.jsonl')
  el('trial').onclick = () => download(example(8000)+'\n','late.jsonl')
  el('lab').onclick = () => select(false)
  el('fileMode').onclick = () => select(true)
  el('reset').onclick = () => clearFile(false)
  el('choose').onclick = () => {
    const input = document.createElement('input')
    input.type = 'file'
    input.accept = '.jsonl,.ndjson,.txt'
    input.onchange = () => auditFile(input.files[0])
    input.click()
  }
  document.ondragover = e => e.preventDefault()
  document.ondrop = e => e.preventDefault()
  const drop = el('drop')
  drop.ondragover = () => drop.classList.add('over')
  drop.ondragleave = () => drop.classList.remove('over')
  drop.ondrop = e => {
    e.preventDefault()
    drop.classList.remove('over')
    auditFile(e.dataTransfer.files.length === 1 ? e.dataTransfer.files[0] : null)
  }
  select(false)
  el('boot').hidden = true
  el('app').hidden = false
} catch {
  el('boot').textContent = '无法启动 WasmGC。请使用新版 Chrome、Edge 或 Firefox 打开原始 HTML 文件。'
}

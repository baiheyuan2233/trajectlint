// Offline 5-Tab Fault Diagnosis Workbench powered purely by MoonBit WasmGC.
// Zero network requests, zero telemetry, zero raw PII/URL/message display.
(function () {
  const wbEl = id => document.getElementById(id)
  const SVG_NS = 'http://www.w3.org/2000/svg'
  const svgEl = (tag, attrs = {}) => {
    const node = document.createElementNS(SVG_NS, tag)
    for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, String(v))
    return node
  }
  let activeJsonl = ''
  let activeLabel = 'order_demo'
  let lastStrict = null
  let lastDiag = null
  let lastMin = null
  let lastPolicy = null
  let tlZoom = 1
  let graphZoom = 1
  let graphPage = 0
  let selectedNodeId = -1
  let highlightedTurnPos = -1
  const PAGE_SIZE = 60

  function switchTab(name) {
    document.querySelectorAll('.wb-tabs [role=tab]').forEach(b =>
      b.setAttribute('aria-selected', b.dataset.tab === name)
    )
    document.querySelectorAll('.wb-pane').forEach(p => {
      p.hidden = p.dataset.pane !== name
    })
    if (name === 'timeline') renderTimeline()
    if (name === 'graph') renderGraph()
    if (name === 'policylab' && !lastPolicy) runPolicyLab()
  }

  function epistemicBadge(cls) {
    const span = document.createElement('span')
    span.className = 'wb-badge ' + (
      cls === 'ProvableViolation' ? 'prov' :
      cls === 'CandidateRootCause' ? 'cand' :
      cls === 'InsufficientEvidence' ? 'ins' :
      cls === 'observed' ? 'obs' :
      cls === 'counterfactual_estimate' ? 'est' : 'unv'
    )
    span.textContent = cls
    return span
  }

  function renderOverview() {
    const kpis = wbEl('wbKpis')
    kpis.replaceChildren()
    if (!lastStrict || !lastDiag) return
    const p = lastStrict.provenance
    const items = [
      ['严格判定', lastStrict.verdict],
      ['轨迹 / 调用', lastStrict.total_trajectories + ' / ' + lastStrict.total_calls],
      ['已验证引用', p.verified_citations + ' / ' + p.total_citations],
      ['可证明违规', lastDiag.total_provable_violations],
      ['候选根因', lastDiag.total_candidate_root_causes],
      ['证据不足', lastDiag.total_insufficient_evidence],
    ]
    for (const [label, val] of items) {
      const box = document.createElement('div')
      box.className = 'wb-kpi'
      const sm = document.createElement('small')
      sm.textContent = label
      const st = document.createElement('strong')
      st.textContent = String(val)
      box.append(sm, st)
      kpis.append(box)
    }

    const rules = wbEl('wbRules')
    rules.replaceChildren()
    const rc = lastStrict.rule_counts || {}
    const entries = Object.entries(rc)
    if (!entries.length) {
      const d = document.createElement('div')
      d.className = 'sub'
      d.textContent = '无风险规则命中。'
      rules.append(d)
    } else {
      for (const [rid, cnt] of entries) {
        const line = document.createElement('div')
        line.className = 'part row'
        const c = document.createElement('code')
        c.textContent = rid
        const n = document.createElement('strong')
        n.className = 'num'
        n.textContent = String(cnt)
        line.append(c, n)
        rules.append(line)
      }
      // Populate target rule selector with real hits
      const sel = wbEl('wbTargetRule')
      const existing = new Set([...sel.options].map(o => o.value))
      for (const [rid] of entries) {
        if (!existing.has(rid)) {
          const opt = document.createElement('option')
          opt.value = rid
          opt.textContent = rid
          sel.append(opt)
        }
      }
      if (rc['R08-FUTURE-EVIDENCE']) sel.value = 'R08-FUTURE-EVIDENCE'
      else sel.value = entries[0][0]
    }

    const roots = wbEl('wbRoots')
    roots.replaceChildren()
    const tr = lastDiag.trajectories[0]
    if (!tr || !tr.root_causes.length) {
      const d = document.createElement('div')
      d.className = 'sub'
      d.textContent = '未检测到根因违规分组。'
      roots.append(d)
    } else {
      for (const g of tr.root_causes.slice(0, 20)) {
        const btn = document.createElement('button')
        btn.className = 'wb-root-btn'
        btn.append(epistemicBadge(g.epistemic))
        const txt = document.createElement('span')
        txt.textContent = g.primary_rule + ' · ' + g.summary_code + ' (聚合 ' + g.grouped_alert_count + ' 条)'
        btn.append(txt)
        btn.onclick = () => {
          selectedNodeId = g.first_violating_node >= 0 ? g.first_violating_node : g.upstream_root_node
          const node = (tr.nodes || []).find(nd => nd.id === selectedNodeId)
          highlightedTurnPos = node ? node.turn_pos : -1
          switchTab('graph')
        }
        roots.append(btn)
      }
    }
  }

  function renderTimeline() {
    const host = wbEl('wbTimelineCanvas')
    host.replaceChildren()
    wbEl('wbTlScale').textContent = tlZoom.toFixed(1) + 'x'
    if (!lastDiag || !lastDiag.trajectories.length) return
    const tr = lastDiag.trajectories[0]
    const nodes = (tr.nodes || []).filter(n => n.has_timestamp)
    if (!nodes.length) {
      host.textContent = '无带时间戳节点。'
      return
    }
    const times = nodes.map(n => Number(n.timestamp_ms))
    const minT = Math.min(...times)
    const maxT = Math.max(minT + 1000, ...times)
    const span = maxT - minT
    const widthPx = Math.round(760 * tlZoom)
    const byCall = new Map()
    const badNodes = new Set()
    for (const rc of tr.root_causes) {
      if (rc.epistemic === 'ProvableViolation') {
        badNodes.add(rc.first_violating_node)
        rc.evidence_path_nodes.forEach(id => badNodes.add(id))
      }
    }
    for (const n of nodes) {
      const key = n.call_pos > 0 ? 'T' + n.turn_pos + '.C' + n.call_pos : 'T' + n.turn_pos + '.' + n.kind
      if (!byCall.has(key)) byCall.set(key, [])
      byCall.get(key).push(n)
    }
    const inner = document.createElement('div')
    inner.style.minWidth = widthPx + 140 + 'px'
    const rows = [...byCall.entries()].slice(0, 60)
    for (const [label, group] of rows) {
      const row = document.createElement('div')
      row.className = 'wb-tl-row'
      if (highlightedTurnPos > 0 && label.startsWith('T' + highlightedTurnPos + '.')) {
        row.style.background = '#fff4ea'
      }
      const lbl = document.createElement('div')
      lbl.className = 'wb-tl-lbl'
      lbl.textContent = label
      const track = document.createElement('div')
      track.className = 'wb-tl-track'
      track.style.width = widthPx + 'px'
      const ts = group.map(x => Number(x.timestamp_ms))
      const lo = ((Math.min(...ts) - minT) / span) * 100
      const hi = ((Math.max(...ts) - minT) / span) * 100
      const isBad = group.some(x => badNodes.has(x.id))
      if (hi > lo) {
        const bar = document.createElement('i')
        bar.className = 'wb-tl-bar' + (isBad ? ' bad' : '')
        bar.style.left = lo + '%'
        bar.style.width = Math.max(1.2, hi - lo) + '%'
        track.append(bar)
      }
      for (const nd of group) {
        const pin = document.createElement('i')
        pin.className = 'wb-tl-pin' + (badNodes.has(nd.id) ? ' bad' : '')
        pin.style.left = ((Number(nd.timestamp_ms) - minT) / span) * 100 + '%'
        pin.title = nd.kind + ' @ +' + (Number(nd.timestamp_ms) - minT) + ' ms'
        track.append(pin)
      }
      row.append(lbl, track)
      inner.append(row)
    }
    if (byCall.size > 60) {
      const note = document.createElement('div')
      note.className = 'sub'
      note.textContent = '已虚拟分页展示前 60 条泳道（共 ' + byCall.size + ' 条）。'
      inner.append(note)
    }
    host.append(inner)
  }

  function renderGraph() {
    const svg = wbEl('wbGraphSvg')
    svg.replaceChildren()
    if (!lastDiag || !lastDiag.trajectories.length) return
    const tr = lastDiag.trajectories[0]
    const allNodes = tr.nodes || []
    const allEdges = tr.edges || []
    const provNodes = new Set()
    const candNodes = new Set()
    const insNodes = new Set()
    for (const rc of tr.root_causes) {
      const set = rc.epistemic === 'ProvableViolation' ? provNodes :
        rc.epistemic === 'CandidateRootCause' ? candNodes : insNodes
      if (rc.first_violating_node >= 0) set.add(rc.first_violating_node)
      if (rc.upstream_root_node >= 0) set.add(rc.upstream_root_node)
      rc.evidence_path_nodes.forEach(id => set.add(id))
      rc.affected_answer_nodes.forEach(id => set.add(id))
    }
    const anomalyOnly = wbEl('wbAnomalyOnly').checked
    const filtered = anomalyOnly ? allNodes.filter(n => provNodes.has(n.id) || candNodes.has(n.id) || insNodes.has(n.id)) : allNodes
    const totalPages = Math.max(1, Math.ceil(filtered.length / PAGE_SIZE))
    if (graphPage >= totalPages) graphPage = totalPages - 1
    if (graphPage < 0) graphPage = 0
    wbEl('wbGraphPage').textContent = (graphPage + 1) + ' / ' + totalPages + (tr.truncated_graph ? ' (已聚合)' : '')
    const pageNodes = filtered.slice(graphPage * PAGE_SIZE, (graphPage + 1) * PAGE_SIZE)
    const idSet = new Set(pageNodes.map(n => n.id))

    const layers = {UserTurn: 0, ToolCallStart: 1, RetryAttempt: 1, ToolCallFinish: 2, ToolDelivery: 3, CitationRef: 4, AssistantAnswer: 5}
    const cols = [[], [], [], [], [], []]
    for (const nd of pageNodes) {
      const c = layers[nd.kind] ?? 2
      cols[c].push(nd)
    }
    const pos = new Map()
    const vw = 960 / graphZoom
    const vh = 400 / graphZoom
    svg.setAttribute('viewBox', '0 0 ' + Math.round(vw) + ' ' + Math.round(vh))
    for (let c = 0; c < 6; c++) {
      const col = cols[c]
      for (let r = 0; r < col.length; r++) {
        const x = 75 + c * 160
        const y = 36 + ((r + 0.5) / Math.max(1, col.length)) * 330
        pos.set(col[r].id, {x, y, nd: col[r]})
      }
    }
    for (const e of allEdges) {
      if (!idSet.has(e.from) || !idSet.has(e.to)) continue
      const a = pos.get(e.from), b = pos.get(e.to)
      const isProv = provNodes.has(e.from) && provNodes.has(e.to)
      const line = svgEl('line', {
        x1: a.x, y1: a.y, x2: b.x, y2: b.y,
        stroke: isProv ? '#b4233d' : (e.epistemic === 'Inferred' ? '#94a3b8' : '#6b8c91'),
        'stroke-width': isProv ? 2.4 : 1.2,
        'stroke-dasharray': e.epistemic === 'Inferred' ? '4 4' : 'none',
        opacity: isProv ? 0.95 : 0.65,
      })
      svg.append(line)
    }
    for (const [id, info] of pos.entries()) {
      const fill = provNodes.has(id) ? '#b4233d' : candNodes.has(id) ? '#c27803' : insNodes.has(id) ? '#64748b' : '#16816d'
      const g = svgEl('g', {style: 'cursor:pointer'})
      g.append(svgEl('circle', {
        cx: info.x, cy: info.y, r: id === selectedNodeId ? 13 : 9,
        fill, stroke: id === selectedNodeId ? '#0f172a' : '#fff', 'stroke-width': id === selectedNodeId ? 3 : 1.5
      }))
      const txt = svgEl('text', {x: info.x, y: info.y + 20, 'text-anchor': 'middle', 'font-size': 9, fill: '#2c4449'})
      txt.textContent = '#' + id + ' ' + info.nd.kind.replace('ToolCall', 'Call')
      g.append(txt)
      g.onclick = () => {
        selectedNodeId = id
        const insp = wbEl('wbNodeInfo')
        insp.replaceChildren()
        const h = document.createElement('strong')
        h.textContent = '节点 #' + id + ' · ' + info.nd.kind
        const d1 = document.createElement('div')
        d1.textContent = '坐标：row ' + info.nd.row + ' / turn ' + info.nd.turn_pos + (info.nd.call_pos ? ' / call ' + info.nd.call_pos : '')
        const d2 = document.createElement('div')
        d2.textContent = '状态标签：' + info.nd.status_tag
        const d3 = document.createElement('div')
        d3.textContent = '分类：' + (provNodes.has(id) ? 'ProvableViolation' : candNodes.has(id) ? 'CandidateRootCause' : insNodes.has(id) ? 'InsufficientEvidence' : 'normal')
        insp.append(h, d1, d2, d3)
        renderGraph()
      }
      svg.append(g)
    }
  }

  function runMinimizer() {
    if (!activeJsonl || !engine) return
    const rule = wbEl('wbTargetRule').value || 'R08-FUTURE-EVIDENCE'
    const seed = Number.parseInt(wbEl('wbSeed').value || '1337', 10) | 0
    const box = wbEl('wbMinResult')
    box.replaceChildren()
    try {
      const t0 = performance.now()
      const rep = engine.minimize(activeJsonl, rule, seed)
      const ms = Math.round(performance.now() - t0)
      lastMin = rep
      const grid = document.createElement('div')
      grid.className = 'wb-kpis'
      const pairs = [
        ['原始 → 最小调用', rep.original_calls + ' → ' + rep.minimized_calls],
        ['调用缩减率', (rep.call_reduction_bps / 100).toFixed(2) + '%'],
        ['字节缩减率', (rep.byte_reduction_bps / 100).toFixed(2) + '%'],
        ['重审 / 缓存命中', rep.reaudit_count + ' / ' + rep.cache_hits],
        ['耗时 (WasmGC)', ms + ' ms'],
        ['最优性声明', rep.optimality_class],
      ]
      for (const [k, v] of pairs) {
        const card = document.createElement('div')
        card.className = 'wb-kpi'
        const sm = document.createElement('small'); sm.textContent = k
        const st = document.createElement('strong'); st.style.fontSize = '15px'; st.textContent = String(v)
        card.append(sm, st)
        grid.append(card)
      }
      const note = document.createElement('p')
      note.className = 'sub'
      note.textContent = '严格 Schema=' + rep.strict_schema_valid + ' · 目标保留=' + rep.target_preserved +
        ' · 逻辑引用绑定=' + rep.logical_binding_preserved + ' · 无新增合成错误=' + rep.no_new_synthetic_errors +
        ' · 全局最优已证明=' + rep.is_global_minimum_proven + '（仅宣称局部最小/依赖切片）。'
      box.append(grid, note)
    } catch {
      box.textContent = '当前样本中未命中规则 ' + rule + ' 或无法缩减。'
    }
  }

  function runPolicyLab() {
    if (!activeJsonl || !engine) return
    const tbody = wbEl('wbPolicyTable').querySelector('tbody')
    tbody.replaceChildren()
    const svg = wbEl('wbParetoSvg')
    svg.replaceChildren()
    const pctBox = wbEl('wbPctSummary')
    pctBox.replaceChildren()
    try {
      const rep = engine.comparePolicies(activeJsonl)
      lastPolicy = rep
      pctBox.textContent = 'Observed P50=' + rep.observed_latency_p50_ms + ' ms · P95=' + rep.observed_latency_p95_ms + ' ms · P99=' + rep.observed_latency_p99_ms + ' ms · 真实结论 ' + rep.observed_verdict + '（模拟不可覆盖 HOLD）'
      const maxX = Math.max(100, ...rep.policies.map(p => Number(p.latency_p95_ms)))
      const maxY = Math.max(1, ...rep.policies.map(p => p.residual_violations))
      const paretoPts = []
      for (const p of rep.policies) {
        const tr = document.createElement('tr')
        if (p.pareto_optimal) tr.className = 'pareto-row'
        const cells = [
          p.policy_id, null, p.latency_p50_ms + 'ms', p.latency_p95_ms + 'ms', p.latency_p99_ms + 'ms',
          (p.evidence_coverage_bps / 100).toFixed(1) + '%', (p.abstention_rate_bps / 100).toFixed(1) + '%',
          p.timeout_cost_ms + 'ms', String(p.residual_violations), p.pareto_optimal ? '★ 最优' : '—',
        ]
        cells.forEach((v, i) => {
          const td = document.createElement('td')
          if (i === 1) td.append(epistemicBadge(p.epistemic_class))
          else td.textContent = v
          tr.append(td)
        })
        tbody.append(tr)
        const cx = 42 + (Number(p.latency_p95_ms) / maxX) * 390
        const cy = 215 - (p.residual_violations / maxY) * 180
        const dot = svgEl('circle', {
          cx, cy, r: p.pareto_optimal ? 6 : 4,
          fill: p.epistemic_class === 'unverifiable_requires_rerun' ? '#94a3b8' : (p.pareto_optimal ? '#076953' : '#c27803'),
        })
        dot.append(svgEl('title'))
        dot.lastChild.textContent = p.policy_id + ' (P95=' + p.latency_p95_ms + 'ms, V=' + p.residual_violations + ')'
        svg.append(dot)
        if (p.pareto_optimal) paretoPts.push({x: cx, y: cy})
      }
      paretoPts.sort((a, b) => a.x - b.x)
      if (paretoPts.length >= 2) {
        svg.insertBefore(svgEl('polyline', {
          points: paretoPts.map(pt => pt.x + ',' + pt.y).join(' '),
          fill: 'none', stroke: '#076953', 'stroke-width': 2, 'stroke-dasharray': '5 3'
        }), svg.firstChild)
      }
      const xLbl = svgEl('text', {x: 235, y: 242, 'text-anchor': 'middle', 'font-size': 11, fill: '#4a6065'})
      xLbl.textContent = 'P95 等待延迟 (ms)'
      const yLbl = svgEl('text', {x: 14, y: 125, 'text-anchor': 'middle', 'font-size': 11, fill: '#4a6065', transform: 'rotate(-90 14 125)'})
      yLbl.textContent = '剩余违规'
      svg.append(xLbl, yLbl)
    } catch {
      pctBox.textContent = '当前输入不支持反事实策略模拟（检查 JSONL 大小与字段限制）。'
    }
  }

  function loadText(text, label) {
    if (!engine) return
    activeJsonl = text
    activeLabel = label
    lastPolicy = null
    lastMin = null
    graphPage = 0
    selectedNodeId = -1
    try {
      lastStrict = engine.strict(text)
      lastDiag = engine.diagnose(text)
      renderOverview()
      renderTimeline()
      renderGraph()
      if (wbEl('wbPolicyTable').closest('.wb-pane') && !wbEl('wbPolicyTable').closest('.wb-pane').hidden) {
        runPolicyLab()
      }
    } catch {
      lastStrict = null
      lastDiag = null
    }
  }

  document.querySelectorAll('.wb-tabs [role=tab]').forEach(btn => {
    btn.onclick = () => switchTab(btn.dataset.tab)
  })
  document.querySelectorAll('#wbSamples [data-sample]').forEach(btn => {
    btn.onclick = () => {
      const k = btn.dataset.sample
      if (k === 'order') loadText(typeof sample === 'string' && sample ? sample : example(8000), 'order_demo')
      else if (k === 'complex') loadText(complexExample(40), 'complex_retry_43')
      else if (k === 'stress') loadText(complexExample(1000), 'stress_1003')
    }
  })
  wbEl('wbTlZoomIn').onclick = () => { tlZoom = Math.min(4, tlZoom * 1.5); renderTimeline() }
  wbEl('wbTlZoomOut').onclick = () => { tlZoom = Math.max(0.5, tlZoom / 1.5); renderTimeline() }
  wbEl('wbTlReset').onclick = () => { tlZoom = 1; renderTimeline() }
  wbEl('wbGraphZoomIn').onclick = () => { graphZoom = Math.min(3, graphZoom * 1.25); renderGraph() }
  wbEl('wbGraphZoomOut').onclick = () => { graphZoom = Math.max(0.5, graphZoom / 1.25); renderGraph() }
  wbEl('wbGraphReset').onclick = () => { graphZoom = 1; graphPage = 0; renderGraph() }
  wbEl('wbAnomalyOnly').onchange = () => { graphPage = 0; renderGraph() }
  wbEl('wbGraphPrev').onclick = () => { graphPage--; renderGraph() }
  wbEl('wbGraphNext').onclick = () => { graphPage++; renderGraph() }
  wbEl('wbRunMin').onclick = runMinimizer
  wbEl('wbRunPolicy').onclick = runPolicyLab
  wbEl('wbExport').onclick = () => {
    download(JSON.stringify({
      label: activeLabel,
      sanitized: true,
      strict_audit: lastStrict,
      causal_diagnosis: lastDiag,
      minimal_reproducer: lastMin,
      policy_comparison: lastPolicy,
    }, null, 2), 'trajectlint-diagnosis-report.json')
  }

  // Initial load once WasmGC engine is ready
  if (engine) {
    loadText(complexExample(40), 'complex_retry_43')
  }
})()

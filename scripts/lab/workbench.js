// Offline 5-Tab Fault Diagnosis Workbench powered purely by MoonBit WasmGC.
// Single-source-of-truth versioned state: every file upload, reset, error, mode
// switch, slider change, or sample switch immediately invalidates stale outputs
// and disables export until fresh results for the active input version arrive.
// Zero network requests, zero telemetry, zero filename/URL/user-content display.
(function () {
  const wbEl = id => document.getElementById(id)
  const SVG_NS = 'http://www.w3.org/2000/svg'
  const svgEl = (tag, attrs = {}) => {
    const node = document.createElementNS(SVG_NS, tag)
    for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, String(v))
    return node
  }
  let wbVersion = 0
  let activeJsonl = ''
  let activeLabel = ''
  let activeSource = 'none'
  let selectedRowIdx = 0
  let lastStrict = null
  let lastDiag = null
  let lastMin = null
  let lastPolicy = null
  let policyViewMode = 'full_batch'
  let tlZoom = 1
  let graphZoom = 1
  let graphPage = 0
  let selectedNodeId = -1
  let highlightedTurnPos = -1
  const PAGE_SIZE = 60
  const DEFAULT_MIN_MSG = '点击“运行最小复现”后，纯 MoonBit 引擎将执行整批严格审计、反向依赖切片与确定性 ddmin。'

  function switchTab(name) {
    document.querySelectorAll('.wb-tabs [role=tab]').forEach(b =>
      b.setAttribute('aria-selected', b.dataset.tab === name)
    )
    document.querySelectorAll('.wb-pane').forEach(p => {
      p.hidden = p.dataset.pane !== name
    })
    if (name === 'timeline') renderTimeline()
    if (name === 'graph') renderGraph()
    if (name === 'policylab' && !lastPolicy && activeJsonl) runPolicyLab()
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

  function resetMinimizerPanel(msg = DEFAULT_MIN_MSG) {
    lastMin = null
    const box = wbEl('wbMinResult')
    if (box) box.textContent = msg
  }

  function resetPolicyPanel(msg = '') {
    lastPolicy = null
    policyViewMode = 'full_batch'
    const viewSel = wbEl('wbPolicyView')
    if (viewSel) {
      viewSel.value = 'full_batch'
      const hOpt = viewSel.querySelector('option[value="holdout_eval"]')
      if (hOpt) hOpt.disabled = true
    }
    const tbody = wbEl('wbPolicyTable')?.querySelector('tbody')
    if (tbody) tbody.replaceChildren()
    wbEl('wbParetoSvg')?.replaceChildren()
    const pct = wbEl('wbPctSummary')
    if (pct) pct.textContent = msg
  }

  function activePolicyCohort(rep) {
    if (!rep) return null
    const h = rep.holdout_evaluation
    if (policyViewMode === 'holdout_eval' && h && h.split_independent) {
      return {
        evaluation_scope: 'holdout_eval',
        row_count: h.eval_row_count,
        answers: h.eval_answers,
        total_citations: h.eval_total_citations,
        observed_verdict: h.eval_observed_verdict,
        observed_p0: h.eval_observed_p0,
        budget_source_summary: h.split_status,
        policies: h.policies || [],
        pareto_frontier_ids: h.pareto_frontier_ids || [],
      }
    }
    return rep.full_batch_evaluation || {
      evaluation_scope: 'full_batch',
      row_count: rep.rows,
      answers: rep.answers,
      total_citations: rep.total_citations,
      observed_verdict: rep.observed_verdict,
      observed_p0: rep.observed_p0,
      budget_source_summary: rep.percentile_budget_window_mode,
      policies: rep.policies || [],
      pareto_frontier_ids: rep.pareto_frontier_ids || [],
    }
  }

  function clearState(msg = '请先选择本地文件或内置样本。') {
    wbVersion++
    activeJsonl = ''
    activeLabel = ''
    activeSource = 'none'
    selectedRowIdx = 0
    selectedNodeId = -1
    highlightedTurnPos = -1
    graphPage = 0
    lastStrict = null
    lastDiag = null
    wbEl('wbExport').disabled = true
    wbEl('wbRunMin').disabled = true
    wbEl('wbRunPolicy').disabled = true
    const rowSel = wbEl('wbRowSelect')
    rowSel.replaceChildren()
    rowSel.hidden = true
    wbEl('wbKpis').replaceChildren()
    wbEl('wbRules').replaceChildren()
    const roots = wbEl('wbRoots')
    roots.replaceChildren()
    const note = document.createElement('div')
    note.className = 'sub'
    note.textContent = msg
    roots.append(note)
    wbEl('wbTimelineCanvas').replaceChildren()
    wbEl('wbGraphSvg').replaceChildren()
    wbEl('wbGraphPage').textContent = '0 / 0'
    wbEl('wbNodeInfo').textContent = msg
    resetMinimizerPanel(msg)
    resetPolicyPanel(msg)
  }

  function currentRow() {
    if (!lastDiag || !lastDiag.trajectories || !lastDiag.trajectories.length) return null
    if (selectedRowIdx < 0 || selectedRowIdx >= lastDiag.trajectories.length) selectedRowIdx = 0
    return lastDiag.trajectories[selectedRowIdx]
  }

  function syncRowSelector() {
    const sel = wbEl('wbRowSelect')
    sel.replaceChildren()
    if (!lastDiag || !lastDiag.trajectories || lastDiag.trajectories.length <= 1) {
      sel.hidden = true
      return
    }
    lastDiag.trajectories.forEach((tr, idx) => {
      const opt = document.createElement('option')
      opt.value = String(idx)
      const bad = (tr.root_causes || []).some(rc => rc.epistemic === 'ProvableViolation' || rc.epistemic === 'InsufficientEvidence')
      opt.textContent = '记录 ' + tr.row + ' · ' + tr.trajectory_ref + (bad ? ' · HOLD' : ' · OK')
      sel.append(opt)
    })
    sel.value = String(selectedRowIdx)
    sel.hidden = false
  }

  function renderOverview() {
    const kpis = wbEl('wbKpis')
    kpis.replaceChildren()
    if (!lastStrict) return
    const p = lastStrict.provenance
    const items = [
      ['严格判定', lastStrict.verdict],
      ['轨迹 / 调用', lastStrict.total_trajectories + ' / ' + lastStrict.total_calls],
      ['已验证引用', p.verified_citations + ' / ' + p.total_citations],
      ['可证明违规', lastDiag ? lastDiag.total_provable_violations : '—'],
      ['候选根因', lastDiag ? lastDiag.total_candidate_root_causes : '—'],
      ['证据不足', lastDiag ? lastDiag.total_insufficient_evidence : '—'],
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
    const sel = wbEl('wbTargetRule')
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
    if (!lastDiag) {
      const d = document.createElement('div')
      d.className = 'sub'
      d.textContent = activeSource === 'local_file_stream_only'
        ? '当前大文件仅支持流式严格审计，已禁用因果图、最小复现与策略面板（未回落到演示数据）。'
        : '当前输入未生成因果诊断图。'
      roots.append(d)
      return
    }
    const allRoots = []
    lastDiag.trajectories.forEach((tr, rIdx) => {
      for (const g of tr.root_causes || []) {
        allRoots.push({tr, rIdx, g})
      }
    })
    if (!allRoots.length) {
      const d = document.createElement('div')
      d.className = 'sub'
      d.textContent = '未检测到根因违规分组。'
      roots.append(d)
    } else {
      for (const {tr, rIdx, g} of allRoots.slice(0, 40)) {
        const btn = document.createElement('button')
        btn.className = 'wb-root-btn'
        btn.dataset.row = String(g.row)
        btn.append(epistemicBadge(g.epistemic))
        const txt = document.createElement('span')
        txt.textContent = '记录 ' + g.row + ' · ' + g.primary_rule + ' · ' + g.summary_code + ' (归并 ' + g.grouped_alert_count + ' 条)'
        btn.append(txt)
        btn.onclick = () => {
          selectedRowIdx = rIdx
          wbEl('wbRowSelect').value = String(rIdx)
          selectedNodeId = g.first_violating_node >= 0 ? g.first_violating_node : g.upstream_root_node
          const node = (tr.nodes || []).find(nd => nd.id === selectedNodeId)
          highlightedTurnPos = node ? node.turn_pos : -1
          const hiddenIds = (g.evidence_path_nodes || []).filter(id => id >= 500)
          if (hiddenIds.length > 0) {
            wbEl('wbNodeInfo').textContent = '记录 ' + g.row + ' 关键路径包含超出前 500 节点截断范围的匿名节点：#' + hiddenIds.slice(0, 12).join(', #') + '。全图统计精确，画布仅展示前 500 节点。'
          }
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
    const tr = currentRow()
    if (!tr) {
      host.textContent = activeSource === 'local_file_stream_only'
        ? '大文件流式模式已禁用时间线面板。'
        : '无可用时间线数据。'
      return
    }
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
      note.textContent = '已截断：仅展示前 60 条泳道（当前截断视图共 ' + byCall.size + ' 条）。'
      inner.append(note)
    }
    host.append(inner)
  }

  function renderGraph() {
    const svg = wbEl('wbGraphSvg')
    svg.replaceChildren()
    const tr = currentRow()
    if (!tr) {
      wbEl('wbGraphPage').textContent = '0 / 0'
      return
    }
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
    wbEl('wbGraphPage').textContent =
      (graphPage + 1) + ' / ' + totalPages +
      (tr.truncated_graph ? ' (已截断: 仅展示前 500 节点 / 1,000 边，全图统计精确)' : '')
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
      svg.append(svgEl('line', {
        x1: a.x, y1: a.y, x2: b.x, y2: b.y,
        stroke: isProv ? '#b4233d' : (e.epistemic === 'Inferred' ? '#94a3b8' : '#6b8c91'),
        'stroke-width': isProv ? 2.4 : 1.2,
        'stroke-dasharray': e.epistemic === 'Inferred' ? '4 4' : 'none',
        opacity: isProv ? 0.95 : 0.65,
      }))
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
    const seed = Number.parseInt(wbEl('wbSeed').value || '1337', 10)
    if (!Number.isSafeInteger(seed) || seed < -2147483648 || seed > 2147483647) {
      resetMinimizerPanel('随机种子必须为合法 32 位整数。')
      return
    }
    const myVer = wbVersion
    const box = wbEl('wbMinResult')
    box.replaceChildren()
    try {
      const t0 = performance.now()
      const rep = engine.minimize(activeJsonl, rule, seed)
      if (myVer !== wbVersion) return
      const ms = Math.round(performance.now() - t0)
      lastMin = rep
      const grid = document.createElement('div')
      grid.className = 'wb-kpis'
      const pairs = [
        ['状态', rep.status],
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
      note.textContent = '目标=' + (rep.target_coordinate || '无') +
        ' · 严格 Schema=' + rep.strict_schema_valid + ' · 目标保留=' + rep.target_preserved +
        ' · 逻辑引用绑定=' + rep.logical_binding_preserved + ' · 无新增合成错误=' + rep.no_new_synthetic_errors +
        ' · 全局最优已证明=' + rep.is_global_minimum_proven + '（仅宣称局部最小/依赖切片）。'
      box.append(grid, note)
    } catch {
      resetMinimizerPanel('当前样本中无法执行目标规则 ' + rule + ' 的最小复现。')
    }
  }

  function renderPolicyReport(rep) {
    const tbody = wbEl('wbPolicyTable').querySelector('tbody')
    tbody.replaceChildren()
    const svg = wbEl('wbParetoSvg')
    svg.replaceChildren()
    const pctBox = wbEl('wbPctSummary')
    pctBox.replaceChildren()
    const viewSel = wbEl('wbPolicyView')
    if (!rep) {
      if (viewSel) {
        viewSel.value = 'full_batch'
        const hOpt = viewSel.querySelector('option[value="holdout_eval"]')
        if (hOpt) hOpt.disabled = true
      }
      pctBox.textContent = activeSource === 'local_file_stream_only'
        ? '大文件流式模式已禁用策略模拟面板。'
        : '当前输入不支持反事实策略模拟（检查 JSONL 大小与字段限制）。'
      return
    }
    lastPolicy = rep
    const h = rep.holdout_evaluation
    const holdoutOk = Boolean(h && h.split_independent)
    if (!holdoutOk && policyViewMode === 'holdout_eval') {
      policyViewMode = 'full_batch'
    }
    if (viewSel) {
      const hOpt = viewSel.querySelector('option[value="holdout_eval"]')
      if (hOpt) {
        hOpt.disabled = !holdoutOk
        hOpt.textContent = holdoutOk
          ? '独立时间留出集比较（train ' + h.train_row_count + ' → eval ' + h.eval_row_count + '）'
          : '独立时间留出集不可用（' + (h?.split_validation_reason || 'single_row') + '）'
      }
      viewSel.value = policyViewMode
    }
    const cohort = activePolicyCohort(rep)
    const rows = cohort.policies || []
    pctBox.textContent =
      '视图=' + cohort.evaluation_scope +
      ' · 分母=' + cohort.row_count + ' 条 / ' + cohort.answers + ' 回答 / ' + cohort.total_citations + ' 引用' +
      ' · 预算来源=' + cohort.budget_source_summary +
      ' · 语义=' + (rep.wait_semantics || 'partial_delivery') +
      ' · 原始结论 ' + cohort.observed_verdict + '（模拟不可覆盖 HOLD）' +
      (cohort.evaluation_scope === 'full_batch'
        ? ' · Observed P50=' + rep.observed_latency_p50_ms + ' / P95=' + rep.observed_latency_p95_ms + ' / P99=' + rep.observed_latency_p99_ms + ' ms'
        : ' · 冻结预算 P90=' + h.frozen_p90_budget_ms + ' / P95=' + h.frozen_p95_budget_ms + ' ms') +
      ' · 统计独立已证明=' + Boolean(h?.statistical_independence_proven)
    const maxX = Math.max(100, ...rows.map(p => Number(p.latency_p95_ms)))
    const maxY = Math.max(1, ...rows.map(p => p.residual_violations))
    const paretoPts = []
    for (const p of rows) {
      const tr = document.createElement('tr')
      if (p.pareto_optimal) tr.className = 'pareto-row'
      const cells = [
        p.policy_id, null, p.projected_verdict + ' (模拟)',
        p.latency_p50_ms + 'ms', p.latency_p95_ms + 'ms', p.latency_p99_ms + 'ms',
        (p.evidence_coverage_bps / 100).toFixed(1) + '%',
        (p.ready_claims ?? 0) + ' / ' + (p.blocked_claims ?? 0),
        (p.abstention_rate_bps / 100).toFixed(1) + '%',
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
      const tNode = svgEl('title')
      tNode.textContent = p.policy_id + ' [' + cohort.evaluation_scope + '] (P95=' + p.latency_p95_ms + 'ms, V=' + p.residual_violations + ')'
      dot.append(tNode)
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
  }

  function runPolicyLab() {
    if (!activeJsonl || !engine) {
      renderPolicyReport(lastPolicy)
      return
    }
    try {
      renderPolicyReport(engine.comparePolicies(activeJsonl))
    } catch {
      renderPolicyReport(null)
    }
  }

  function applyResult({source, label, strict, diag, policy, textForMin}) {
    wbVersion++
    activeSource = source
    activeLabel = label
    activeJsonl = textForMin || ''
    lastStrict = strict
    lastDiag = diag
    lastMin = null
    lastPolicy = policy || null
    policyViewMode = 'full_batch'
    graphPage = 0
    selectedNodeId = -1
    highlightedTurnPos = -1
    selectedRowIdx = 0
    if (diag && diag.trajectories) {
      const badIdx = diag.trajectories.findIndex(tr =>
        (tr.root_causes || []).some(rc => rc.epistemic === 'ProvableViolation' || rc.epistemic === 'InsufficientEvidence')
      )
      if (badIdx >= 0) selectedRowIdx = badIdx
    }
    wbEl('wbExport').disabled = !lastStrict
    wbEl('wbRunMin').disabled = !activeJsonl
    wbEl('wbRunPolicy').disabled = !activeJsonl
    resetMinimizerPanel(activeJsonl ? DEFAULT_MIN_MSG : '大文件流式模式已禁用最小复现面板。')
    syncRowSelector()
    renderOverview()
    renderTimeline()
    renderGraph()
    renderPolicyReport(lastPolicy)
  }

  function loadDirect(text, label, source = 'builtin_sample') {
    if (!engine) return
    try {
      const strict = engine.strict(text)
      const diag = engine.diagnose(text)
      applyResult({source, label, strict, diag, policy: null, textForMin: text})
    } catch {
      clearState('当前样本无法解析。')
    }
  }

  // Expose versioned hook for app.js file upload / reset / mode switches
  globalThis.__tlWorkbench = {
    clear: clearState,
    applyFileResult: applyResult,
    loadDirect,
  }

  document.querySelectorAll('.wb-tabs [role=tab]').forEach(btn => {
    btn.onclick = () => switchTab(btn.dataset.tab)
  })
  wbEl('wbRowSelect').onchange = e => {
    selectedRowIdx = Number.parseInt(e.target.value, 10) || 0
    selectedNodeId = -1
    highlightedTurnPos = -1
    graphPage = 0
    renderTimeline()
    renderGraph()
  }
  document.querySelectorAll('#wbSamples [data-sample]').forEach(btn => {
    btn.onclick = () => {
      const k = btn.dataset.sample
      if (k === 'order') loadDirect(typeof sample === 'string' && sample ? sample : example(8000), 'order_demo', 'builtin_sample')
      else if (k === 'partial') loadDirect(partialExample(), 'partial_delivery_demo', 'builtin_sample')
      else if (k === 'complex') loadDirect(complexExample(40), 'complex_retry_43', 'builtin_sample')
      else if (k === 'stress') loadDirect(complexExample(1000), 'stress_1003', 'builtin_sample')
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
  wbEl('wbPolicyView').onchange = e => {
    policyViewMode = e.target.value === 'holdout_eval' ? 'holdout_eval' : 'full_batch'
    if (lastPolicy) renderPolicyReport(lastPolicy)
  }
  wbEl('wbExport').onclick = () => {
    if (!lastStrict) return
    download(JSON.stringify({
      input_version: wbVersion,
      source: activeSource,
      label: activeLabel,
      selected_row: selectedRowIdx + 1,
      sanitized: true,
      strict_audit: lastStrict,
      causal_diagnosis: lastDiag,
      minimal_reproducer: lastMin,
      policy_comparison: lastPolicy,
      policy_comparison_active_view: activePolicyCohort(lastPolicy),
    }, null, 2), 'trajectlint-diagnosis-report.json')
  }

  // Initial sync matches app.js initial visible Order Demo (never a disconnected demo!)
  if (engine && typeof sample === 'string' && sample) {
    loadDirect(sample, 'order_demo', 'experiment_sample')
  }
})()

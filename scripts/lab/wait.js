// Every displayed result is produced by a full MoonBit strict re-audit.
function waitBatch() {
  return [5000,6045,6350,7200,10200,6300].map((at,i) => {
    const row = JSON.parse(example(at,i === 5 ? 'email' : 'timing'))
    row.id += '_'+i
    row.referenced_call_ids = row.referenced_call_ids.map(id => id+'_'+i)
    const t = row.turns[1]
    t.citations.forEach(c => { c.call_ids = c.call_ids.map(id => id+'_'+i) })
    t.tool_calls.forEach(c => {
      c.call_id += '_'+i
      c.content += ' Trial '+i+'.'
    })
    return JSON.stringify(row)
  }).join('\n')+'\n'
}

let currentReplay = null
function drawReplay(data, source) {
  currentReplay = data
  const pane = el('policy')
  pane.hidden = !data
  if (!data) return
  el('origin').textContent = source+' · '+data.rows+' 条轨迹'
  const base = data.policies[0]
  el('observed').textContent = '原始审计  '+base.verdict
  el('observed').dataset.tone = base.verdict
  const chart = el('bars')
  chart.replaceChildren()
  const labels = ['原始','100 ms','500 ms','2 s','10 s','60 s']
  const buttons = []
  function show(i) {
    const p = data.policies[i]
    buttons.forEach((b,k) => b.setAttribute('aria-pressed',i === k))
    el('cap').textContent = i ? '模拟 · 最多等 '+labels[i] : '实际记录 · 不等待'
    el('projected').textContent = p.verdict
    el('projected').dataset.tone = p.verdict
    el('edges').textContent = base.late_edges+' → '+p.late_edges
    el('changes').textContent = p.shifted_answers+' / '+data.answers
    el('cost').textContent = '≤ '+Number(p.wait_upper_ms).toLocaleString('en-US')+' ms'
    const fmt = v => Number(v).toLocaleString('en-US')
    el('timeoutCost').textContent = i ? '总推进时长 '+fmt(p.modeled_total_ms)+' ms（其中超时已耗 '+fmt(p.timeout_cost_ms)+' ms，子集不重复叠加；预算耗尽 '+(p.budget_exhausted_count ?? 0)+' / 下一轮中断 '+(p.next_turn_interrupted_count ?? 0)+' / 交付齐备 '+(p.delivered_complete_count ?? 0)+' / 不可模拟 '+(p.unsimulatable_count ?? 0)+'）' : '基线：不增加等待时间'
    el('remaining').textContent = p.p0+' 项'
    el('policyNote').textContent = !i ? '原始数据保持不变。选择其他预算进行对照（语义：partial_delivery）。' :
      p.late_edges ? '仍有迟交引用。部分先到结果可被挽回，超预算或不可回放回答保持原样（partial_delivery）。' :
      p.verdict === 'HOLD' ? '迟交引用已清零，仍有阻断项。'+(source === '混合样本' ? '第 6 条含邮箱，等待无法消除隐私风险。' : '请回到原始报告查看其他问题。') :
      '本次模拟通过。仅用于评估等待策略，不能据此发布原始数据。'
  }
  data.policies.forEach((p,i) => {
    const b = document.createElement('button')
    const title = document.createElement('span')
    title.textContent = labels[i]
    const rail = document.createElement('span')
    rail.className = 'rail'
    const bar = document.createElement('i')
    bar.style.width = (100*p.late_edges/Math.max(1,base.late_edges))+'%'
    rail.append(bar)
    const num = document.createElement('b')
    num.textContent = p.late_edges
    b.append(title,rail,num)
    b.setAttribute('aria-label',labels[i]+'，剩余迟交引用 '+p.late_edges)
    b.onclick = () => show(i)
    buttons.push(b)
    chart.append(b)
  })
  const best = Math.min(...data.policies.map(p => p.late_edges))
  show(base.late_edges ? Math.max(1,data.policies.findIndex(p => p.late_edges === best)) : 0)
  const why = {wait:'等待交付',unsupported:'证据不完整或不适用',next_turn:'触及下一轮',over_limit:'超过 60 秒'}
  el('reasons').textContent = '可模拟 '+data.candidates+' 条回答 · 未纳入 '+data.excluded+' 条 · 查看定位'
  const list = el('paths')
  list.replaceChildren()
  for (const d of data.details) {
    const line = document.createElement('div')
    line.textContent = '记录 '+d.row+' · 第 '+d.turn+' 轮　'+why[d.reason]+
      (d.critical_call ? ' · 第 '+d.critical_turn+' 轮调用 '+d.critical_call : '')+
      (d.wait_ms ? ' · 最少整数预算 '+d.wait_ms+' ms' : '')
    list.append(line)
  }
  if (data.omitted) list.append('另有 '+data.omitted+' 条未展示。')
  if (!data.details.length) list.append('没有需要调整或排除的回答。')
}
function replayDemo(mixed) {
  el('useOne').setAttribute('aria-pressed',!mixed)
  el('useBatch').setAttribute('aria-pressed',mixed)
  drawReplay(engine.replayPartial(mixed ? waitBatch() : sample),mixed ? '混合样本' : '当前订单')
}
el('useOne').onclick = () => replayDemo(false)
el('useBatch').onclick = () => replayDemo(true)
el('batchFile').onclick = () => download(waitBatch(),'mixed.jsonl')
el('policySave').onclick = () => {
  if (currentReplay) download(JSON.stringify({simulation_only:true,wait_semantics:currentReplay.wait_semantics || 'partial_delivery',...currentReplay},null,2),'wait-replay.json')
}

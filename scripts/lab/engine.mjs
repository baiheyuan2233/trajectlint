// Portable binding. The input is raw JSONL, never JSON.parse/stringify before validation.
export function createAudit(wasm) {
  const api = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports
  function encode(text) {
    const buf = api.text_begin()
    for (const ch of text) {
      const n = ch.codePointAt(0)
      if ((n >= 0xd800 && n <= 0xdfff) || !api.text_push(buf, n)) throw Error('unicode')
    }
    return api.text_end(buf)
  }
  function decode(ref) {
    let result = ''
    for (let i = 0, n = api.text_length(ref); i < n; i++) {
      result += String.fromCharCode(api.text_unit(ref, i))
    }
    return result
  }
  function report(ref) {
    const data = decode(ref)
    if (!data) throw Error('invalid')
    return JSON.parse(data)
  }
  return {
    replay: text => report(api.replay_wait(encode(text))),
    replayPartial: text => report(api.replay_wait_partial(encode(text))),
    strict: text => report(api.audit_publishable(encode(text))),
    base: text => report(api.audit(encode(text))),
    diagnose: text => report(api.diagnose_causal(encode(text))),
    minimize: (text, rule = 'R08-FUTURE-EVIDENCE', seed = 1337) =>
      report(api.minimize_fault(encode(text), encode(rule), seed | 0)),
    comparePolicies: text => report(api.compare_policies(encode(text))),
    comparePoliciesSplit: (history, evalText) =>
      report(api.compare_policies_split(encode(history), encode(evalText))),
    // Each reader owns one handle. Keep the BOM for the MoonBit parser.
    async read(blob, progress = () => {}, chunkSize = 65536) {
      if (!blob.size || blob.size > 16 * 1024 * 1024) throw Error('size')
      if (!Number.isSafeInteger(chunkSize) || chunkSize < 1) throw Error('chunk')
      const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true })
      const h = api.stream_begin_publishable()
      let done = false, width = 0
      try {
        for (let start = 0; start < blob.size; start += chunkSize) {
          const end = Math.min(blob.size, start + chunkSize)
          const bytes = new Uint8Array(await blob.slice(start, end).arrayBuffer())
          for (const b of bytes) {
            width = b === 10 ? 0 : width + 1
            if (width > 262144) throw Error('line')
          }
          const text = decoder.decode(bytes, {stream: end < blob.size})
          if (text && api.text_length(api.stream_feed(h, encode(text)))) throw Error('invalid')
          progress(end / blob.size)
        }
        const result = api.stream_finish(h)
        done = true
        return report(result)
      } finally {
        if (!done) api.stream_abort(h)
      }
    },
  }
}

// Synthetic event clock in milliseconds. Only the delivery time is varied by the slider.
export function example(at, variant = 'timing', nano = false) {
  const iso = ms => new Date(Date.UTC(2026, 11, 1) + ms).toISOString()
  const calls = ['stock', 'price'].map((id, i) => ({
    call_id: id, tool_name: id + '_lookup', url: 'https://shop.invalid/' + id,
    started_at: iso(i ? 1500 : 500), finished_at: iso(i ? 3500 : 2000),
    execution_mode: 'async', delivered_at: iso(i ? at : 2500),
    status:'success', http_status:200,
    content: i ? 'Synthetic price record for item 13. Current retail price is CNY 89, effective for this month.' :
      'Synthetic inventory record for item 13. Available in warehouse A, with twelve units in stock.'
  }))
  if (nano) calls[1].delivered_at = iso(6000).replace('.000Z','.000000001Z')
  const row = {id:'order_demo',overall_status:'success',unresolved_items:[],referenced_call_ids:['stock','price'],
    turns:[
      {turn_index:1,role:'user',timestamp:iso(0),content:'13 号商品有货吗？多少钱？'},
      {turn_index:2,role:'assistant',timestamp:iso(6000),content:'有货，售价 89 元。',
        citations:[{claim_id:'in_stock',call_ids:['stock'],role:'supporting'},
          {claim_id:'sale_price',call_ids:[variant === 'missing' ? 'unknown' : 'price'],role:'supporting'}],
        tool_calls:calls}
    ]}
  if (variant === 'email') row.turns[0].content += ' 请邮件回复 sample@trace.invalid'
  return JSON.stringify(row)
}

// Staged partial-delivery synthetic sample: stock delivers at +200ms, price at +2000ms.
export function partialExample() {
  const row = JSON.parse(example(8000, 'timing'))
  row.id = 'partial_delivery_demo'
  row.turns[1].tool_calls[0].delivered_at = new Date(Date.UTC(2026, 11, 1) + 6200).toISOString()
  return JSON.stringify(row)
}

// Complex multi-branch synthetic trajectory with timeout -> retry -> late delivery
// plus `noiseCalls` unrelated background parallel calls for Causal Graph & Minimizer demos.
export function complexExample(noiseCalls = 40) {
  const iso = ms => new Date(Date.UTC(2026, 11, 1) + ms).toISOString()
  const calls = [
    {
      call_id: 'stock_1', tool_name: 'stock_lookup', url: 'https://shop.invalid/stock',
      started_at: iso(500), finished_at: iso(2000), execution_mode: 'async', delivered_at: iso(2500),
      parallel_group: 'order_g1', status: 'success', http_status: 200,
      content: 'Synthetic inventory record for item 13 confirming twelve units available in warehouse A.'
    },
    {
      call_id: 'price_try1', tool_name: 'price_lookup', url: 'https://shop.invalid/price',
      started_at: iso(1000), finished_at: iso(3000), execution_mode: 'async', delivered_at: iso(3200),
      parallel_group: 'order_g1', status: 'failed', http_status: 504,
      error_snippet: 'gateway timeout waiting for pricing upstream'
    },
    {
      call_id: 'price_try2', tool_name: 'price_lookup', url: 'https://shop.invalid/price',
      started_at: iso(3500), finished_at: iso(5000), execution_mode: 'async', delivered_at: iso(8000),
      retry_of: 'price_try1', status: 'success', http_status: 200,
      content: 'Synthetic price record for item 13 confirming retail price CNY 89 effective today.'
    },
  ]
  const refs = ['stock_1', 'price_try1', 'price_try2']
  for (let i = 0; i < noiseCalls; i++) {
    const id = 'aux_' + i
    calls.push({
      call_id: id, tool_name: 'aux_lookup', url: 'https://aux.invalid/item/' + i,
      started_at: iso(150 + (i % 1200)), finished_at: iso(250 + (i % 1200)),
      execution_mode: 'async', delivered_at: iso(320 + (i % 1200)),
      status: 'success', http_status: 200,
      content: 'Synthetic unrelated background lookup payload number ' + i + ' exceeding minimum byte threshold.'
    })
    refs.push(id)
  }
  return JSON.stringify({
    id: 'complex_order_demo',
    overall_status: 'success',
    unresolved_items: [],
    referenced_call_ids: refs,
    turns: [
      {turn_index: 1, role: 'user', timestamp: iso(0), content: '13 号商品有货吗？多少钱？（含超时重试与并行噪声）'},
      {
        turn_index: 2, role: 'assistant', timestamp: iso(6000), content: '有货，售价 89 元。',
        citations: [
          {claim_id: 'in_stock', call_ids: ['stock_1'], role: 'supporting'},
          {claim_id: 'sale_price', call_ids: ['price_try2'], role: 'supporting'},
        ],
        tool_calls: calls,
      }
    ]
  })
}

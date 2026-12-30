// Pure, zero-dependency paired scenario metrics and independent event-time oracle.
// Enforces binding by stable `(scenario_id, repeat_index)` — NEVER by sorted position.

export function pctNearestRank(sorted, p) {
  if (!sorted.length) return 0
  const rank = Math.ceil((sorted.length * p) / 100)
  return sorted[Math.max(0, Math.min(sorted.length - 1, rank - 1))]
}

function round2(n) {
  return Math.round(n * 100) / 100
}

function buildKeyedMap(records, side) {
  if (!Array.isArray(records)) {
    throw new Error(`${side} records must be an array`)
  }
  const map = new Map()
  for (const r of records) {
    if (!r || typeof r.scenario_id !== 'string' || r.scenario_id.length === 0) {
      throw new Error(`${side} record missing non-empty scenario_id`)
    }
    if (!Number.isInteger(r.repeat_index) || r.repeat_index < 0) {
      throw new Error(`${side} record invalid repeat_index for ${r.scenario_id}`)
    }
    if (!Number.isFinite(r.budget_ms) || r.budget_ms < 0) {
      throw new Error(`${side} record invalid budget_ms for ${r.scenario_id}#${r.repeat_index}`)
    }
    if (!Number.isFinite(r.ms) || r.ms < 0) {
      throw new Error(`${side} record invalid ms for ${r.scenario_id}#${r.repeat_index}`)
    }
    const pairKey = `${r.scenario_id}#${r.repeat_index}`
    if (map.has(pairKey)) {
      throw new Error(`Duplicate pair_key in ${side}: ${pairKey}`)
    }
    map.set(pairKey, {
      scenario_id: r.scenario_id,
      repeat_index: r.repeat_index,
      pair_key: pairKey,
      budget_ms: r.budget_ms,
      ms: r.ms,
    })
  }
  return map
}

/**
 * Computes paired prediction-vs-execution latency metrics bound strictly by
 * `(scenario_id, repeat_index)`. Throws on duplicate keys, missing pairs, or
 * mismatched budgets. When `observedRecords` is null/undefined (unexecuted group),
 * returns null for all observed and delta fields.
 */
export function computePairedPolicyMetrics({ predictedRecords, observedRecords }) {
  const predMap = buildKeyedMap(predictedRecords, 'predicted')
  if (predMap.size === 0) {
    throw new Error('predictedRecords must not be empty')
  }
  const predSorted = [...predMap.values()].map(x => x.ms).sort((a, b) => a - b)
  const predicted_p50_ms = pctNearestRank(predSorted, 50)
  const predicted_p95_ms = pctNearestRank(predSorted, 95)

  if (observedRecords === null || observedRecords === undefined) {
    return {
      sample_count: predMap.size,
      predicted_p50_ms,
      predicted_p95_ms,
      observed_p50_ms: null,
      observed_p95_ms: null,
      quantile_p50_delta_ms: null,
      quantile_p95_delta_ms: null,
      max_paired_abs_delta_ms: null,
      mean_paired_abs_delta_ms: null,
      pairs: null,
    }
  }

  const obsMap = buildKeyedMap(observedRecords, 'observed')
  for (const k of predMap.keys()) {
    if (!obsMap.has(k)) {
      throw new Error(`Missing observed pair for pair_key: ${k}`)
    }
  }
  for (const k of obsMap.keys()) {
    if (!predMap.has(k)) {
      throw new Error(`Missing predicted pair for pair_key: ${k}`)
    }
  }

  const keys = [...predMap.keys()].sort()
  const pairs = []
  let maxAbs = 0
  let sumAbs = 0
  for (const k of keys) {
    const p = predMap.get(k)
    const o = obsMap.get(k)
    if (p.budget_ms !== o.budget_ms) {
      throw new Error(`Mismatched budget_ms for pair_key ${k}: predicted=${p.budget_ms} observed=${o.budget_ms}`)
    }
    const absDelta = Math.abs(p.ms - o.ms)
    if (absDelta > maxAbs) maxAbs = absDelta
    sumAbs += absDelta
    pairs.push({
      scenario_id: p.scenario_id,
      repeat_index: p.repeat_index,
      pair_key: k,
      budget_ms: p.budget_ms,
      predicted_ms: p.ms,
      observed_ms: o.ms,
      abs_delta_ms: absDelta,
    })
  }

  const obsSorted = [...obsMap.values()].map(x => x.ms).sort((a, b) => a - b)
  const observed_p50_ms = pctNearestRank(obsSorted, 50)
  const observed_p95_ms = pctNearestRank(obsSorted, 95)

  return {
    sample_count: pairs.length,
    predicted_p50_ms,
    predicted_p95_ms,
    observed_p50_ms,
    observed_p95_ms,
    quantile_p50_delta_ms: predicted_p50_ms - observed_p50_ms,
    quantile_p95_delta_ms: predicted_p95_ms - observed_p95_ms,
    max_paired_abs_delta_ms: maxAbs,
    mean_paired_abs_delta_ms: round2(sumAbs / pairs.length),
    pairs,
  }
}

/**
 * Independent event-time reference oracle computed purely from raw timestamps
 * and logical `claim_id` grouping per assistant turn — NEVER invokes TrajectLint
 * policy simulation functions.
 */
export function independentEventTimeOracle(row, policyKind, budgetMs = 0) {
  const turns = row.turns || []
  const callsById = new Map()
  for (const t of turns) {
    for (const tc of t.tool_calls || []) {
      callsById.set(tc.call_id, tc)
    }
  }

  let totalWaitMs = 0
  let totalTimeoutSpentMs = 0
  let lateCitations = 0
  let readyClaims = 0
  let blockedClaims = 0
  let anyUnverifiable = false
  let cutoffReasons = []

  for (let k = 0; k < turns.length; k++) {
    const t = turns[k]
    if (t.role !== 'assistant') continue
    const tAns = Date.parse(t.timestamp)
    const nextTurn = k + 1 < turns.length ? Date.parse(turns[k + 1].timestamp) : null
    const citations = t.citations || []

    // Inspect all referenced delivery instants
    const lateDeltas = []
    let unsimulatable = false
    for (const cit of citations) {
      for (const cid of cit.call_ids || []) {
        const tc = callsById.get(cid)
        if (!tc || tc.retry_of || (tc.execution_mode === 'async' && !tc.delivered_at)) {
          unsimulatable = true
          anyUnverifiable = true
          continue
        }
        const delStr = tc.delivered_at || tc.finished_at
        const tDel = Date.parse(delStr)
        if (tDel > tAns) lateDeltas.push(tDel - tAns)
      }
    }

    let waitMs = 0
    let timedOut = false
    let cutoff = 'delivered_complete'
    if (lateDeltas.length === 0 && !unsimulatable) {
      cutoff = 'delivered_complete'
    } else if (unsimulatable) {
      cutoff = 'unsimulatable'
    } else {
      const cap =
        policyKind === 'immediate_answer' ? 0 :
        policyKind === 'wait_first_delivery_280ms' ? 280 :
        policyKind === 'fixed_wait_500ms' ? 500 :
        policyKind === 'wait_all_required' ? Math.max(...lateDeltas) :
        policyKind === 'percentile_budget_p90' ? budgetMs :
        budgetMs

      // Trigger: first_new_late_delivery for wait_first_delivery_280ms, else all_required
      const goalDelta =
        policyKind === 'wait_first_delivery_280ms'
          ? Math.min(...lateDeltas)
          : Math.max(...lateDeltas)

      if (cap <= 0) {
        waitMs = 0
        timedOut = false
        cutoff = 'budget_exhausted'
      } else {
        const hitBudget = goalDelta > cap
        let targetDelta = hitBudget ? cap : goalDelta
        let hitNext = false
        if (nextTurn !== null) {
          const nextDelta = nextTurn - tAns
          if (nextDelta <= targetDelta) {
            hitNext = true
            const predDelta = nextDelta - 1
            targetDelta = predDelta > 0 ? predDelta : 0
          }
        }
        waitMs = targetDelta
        if (hitNext) {
          cutoff = 'next_turn_interrupted'
          timedOut = true
        } else if (hitBudget) {
          cutoff = 'budget_exhausted'
          timedOut = true
        } else {
          cutoff = 'delivered_complete'
          timedOut = false
        }
      }
    }

    totalWaitMs += waitMs
    if (timedOut) totalTimeoutSpentMs += waitMs
    cutoffReasons.push(cutoff)

    // Group logical claims per assistant turn
    const effAns = tAns + waitMs
    const claimOk = new Map()
    const claimOrder = []
    citations.forEach((cit, idx) => {
      const key = cit.claim_id ? `id:${cit.claim_id}` : `anon:${idx + 1}`
      if (!claimOk.has(key)) {
        claimOk.set(key, true)
        claimOrder.push(key)
      }
      if (!cit.call_ids || cit.call_ids.length === 0) {
        claimOk.set(key, false)
        anyUnverifiable = true
        return
      }
      for (const cid of cit.call_ids) {
        const tc = callsById.get(cid)
        if (!tc || tc.status !== 'success') {
          claimOk.set(key, false)
          continue
        }
        const delStr = tc.delivered_at || tc.finished_at
        if (!delStr || Date.parse(delStr) > effAns) {
          claimOk.set(key, false)
          lateCitations++
        }
      }
    })
    for (const key of claimOrder) {
      if (claimOk.get(key)) readyClaims++
      else blockedClaims++
    }
  }

  return {
    wait_ms: totalWaitMs,
    timeout_spent_ms: totalTimeoutSpentMs,
    cutoff_reason: cutoffReasons.length === 1 ? cutoffReasons[0] : cutoffReasons.join(','),
    late_citations: lateCitations,
    ready_claims: readyClaims,
    blocked_claims: blockedClaims,
    verdict: lateCitations === 0 && !anyUnverifiable ? 'GO' : 'HOLD',
  }
}

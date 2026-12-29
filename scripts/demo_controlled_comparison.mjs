import {existsSync, readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'

// Three same-source controlled comparisons executed against the REAL MoonBit bridge
// (zero hardcoded pass/fail outcomes):
//   Case 1: Privacy-hit only (email residual, valid provenance)
//   Case 2: Future-evidence only (clean privacy, steps present, cross-turn future citation)
//   Case 3: Structurally valid but missing/unverifiable evidence (clean privacy, no citations)
//   Control: Fixed clean trajectory (privacy GO, base GO, strict provenance GO)
// Explicitly separates: public data (OpenHands, unavailable for provenance due to missing timestamps/bindings),
// controlled injection (this script), self-built consumer, and external adoption (0).

const relBridge = resolve('_build/js/release/build/cmd/bridge/bridge.js')
const dbgBridge = resolve('_build/js/debug/build/cmd/bridge/bridge.js')
const {audit, audit_provenance} = await import(pathToFileURL(existsSync(relBridge) ? relBridge : dbgBridge))

const baseDoc = JSON.parse(readFileSync('examples/future_evidence_fixed.jsonl', 'utf8'))
const futureRaw = readFileSync('examples/future_evidence.jsonl', 'utf8')

const casePrivacy = structuredClone(baseDoc)
casePrivacy.turns[0].content = 'Please notify ops@corp.invalid after checking docs.'

const caseMissingCit = structuredClone(baseDoc)
delete caseMissingCit.turns[1].citations
delete caseMissingCit.turns[3].citations

function evaluateVariant(name, raw) {
  const baseRep = JSON.parse(audit(raw))
  const compatRep = JSON.parse(audit_provenance(raw, false))
  const strictRep = JSON.parse(audit_provenance(raw, true))
  const rules = [...new Set(strictRep.findings.map(f => f.rule_id))].sort()
  const echoLeak = raw.includes('ops@corp.invalid') && JSON.stringify(strictRep).includes('ops@corp.invalid')
  if (echoLeak) throw new Error('sentinel leaked into report!')
  return {
    variant: name,
    base_audit: {verdict: baseRep.verdict, score: baseRep.score},
    provenance_compat: {verdict: compatRep.verdict, score: compatRep.score},
    provenance_strict: {
      verdict: strictRep.verdict,
      score: strictRep.score,
      p0_count: strictRep.p0_count,
      verified_citations: strictRep.provenance.verified_citations,
      failed_citations: strictRep.provenance.failed_citations,
      unverifiable_citations: strictRep.provenance.unverifiable_citations,
      turns_missing_citations: strictRep.provenance.turns_missing_citations,
    },
    strict_rules: rules,
    sentinel_echoed: echoLeak,
  }
}

const results = [
  evaluateVariant('privacy_only', JSON.stringify(casePrivacy)),
  evaluateVariant('future_evidence_only', futureRaw),
  evaluateVariant('missing_citations_only', JSON.stringify(caseMissingCit)),
  evaluateVariant('fixed_clean_control', JSON.stringify(baseDoc)),
]

console.log(JSON.stringify({
  ok: true,
  evidence_categories: {
    public_data_openhands: {windows: ['0..31', '32..63'], answer_provenance: 'unavailable (missing timezone/citations/delivery)'},
    controlled_synthetic_comparisons: results,
    self_built_consumers: ['integration/consumer', 'integration/demo_60s', 'examples/consumer_ci'],
    independent_third_party_adoption: 0,
  },
}, null, 2))

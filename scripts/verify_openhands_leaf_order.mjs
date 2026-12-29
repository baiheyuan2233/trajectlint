import {spawnSync} from 'node:child_process'
import {mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

// Cross-language canonical leaf-order verification between Node.js and Python:
// Uses a synthetic fixture containing out-of-order nested objects, integer-like keys
// ("10", "2", "1"), Unicode keys/values, empty strings, nulls, and nested arrays.
// Asserts 100% identical (leaf_index, field, utf8_bytes, length_bucket) tuples
// matching `scripts/sample_openhands_unchanged_v2.mjs` and `scripts/openhands_local_review.py`.
// Prints aggregate counts ONLY.

const assert = (c, m) => { if (!c) { console.error('LEAF_ORDER FAILED:', m); process.exit(1) } }
const bucketOf = b => b < 1024 ? '<1KiB' : b < 16384 ? '1..16KiB' : b < 163840 ? '16..160KiB' : '>160KiB'

// JS UTF-16 code-unit sort matches Python Unicode codepoint sort on BMP keys; compare strictly.
function sortCanonical(v) {
  if (Array.isArray(v)) return v.map(sortCanonical)
  if (v && typeof v === 'object') {
    const keys = Object.keys(v).sort()
    const out = {}
    for (const k of keys) out[k] = sortCanonical(v[k])
    return out
  }
  return v
}

function collectLeavesJs(rows) {
  const out = []
  let idx = 0
  const walk = (x, field) => {
    if (typeof x === 'string' && x) {
      idx++
      const b = Buffer.byteLength(x, 'utf8')
      out.push([idx, field, b, bucketOf(b)])
    } else if (Array.isArray(x)) {
      for (const v of x) walk(v, field)
    } else if (x && typeof x === 'object') {
      for (const v of Object.values(x)) walk(v, field)
    }
  }
  for (const r of rows) {
    for (const ev of r.trajectory ?? []) {
      for (const fk of ['content', 'message', 'extras']) walk(ev[fk], fk)
    }
  }
  return out
}

const synthetic = [
  {
    trajectory: [
      {
        extras: {'10': 'ten', '2': 'two', '1': '', '空': '中文值', 'z': null, 'a': [{'b': 'arr_b', 'a': 'arr_a'}, 'str_item', '']},
        message: 'msg_unicode_🚀_' + '中'.repeat(400),
        content: 'top_content',
      },
      {
        content: '',
        message: null,
        extras: {'k2': 'v2', 'k1': 'A'.repeat(1024), '100': 'hundred', '20': 'twenty'},
      },
    ],
  },
]

const tmp = mkdtempSync(join(tmpdir(), 'tl-leaf-order-'))
try {
  // Serialize in canonical sorted order (JSON.stringify preserves JS insertion order;
  // note: JS Object.keys ALWAYS places array-index integer keys "1","2","10" BEFORE string keys!
  // Check explicitly whether canonical JSON round-tripped differs from Python json.loads order!)
  const canonicalJson = JSON.stringify(sortCanonical(synthetic))
  const inFile = join(tmp, 'syn.json')
  writeFileSync(inFile, canonicalJson, 'utf8')

  const jsLeaves = collectLeavesJs(JSON.parse(canonicalJson))

  // Note: Python dict preserves JSON file key order (including "1","2","10" from canonicalJson).
  // Both scripts MUST walk in the exact serialized canonical JSON order (NOT re-sorting differently!).
  const pyCode = `
import json, sys
data = json.load(open(sys.argv[1], encoding='utf-8'))
def bucket(b):
    return '<1KiB' if b < 1024 else '1..16KiB' if b < 16384 else '16..160KiB' if b < 163840 else '>160KiB'
out = []
idx = 0
def walk(x, field):
    global idx
    if isinstance(x, str) and x:
        idx += 1
        b = len(x.encode('utf-8'))
        out.append([idx, field, b, bucket(b)])
    elif isinstance(x, list):
        for v in x: walk(v, field)
    elif isinstance(x, dict):
        for v in x.values(): walk(v, field)
for r in data:
    for ev in r.get('trajectory', []):
        for fk in ('content', 'message', 'extras'):
            walk(ev.get(fk), fk)
print(json.dumps(out))
`
  let py = spawnSync('python3', ['-c', pyCode, inFile], {encoding: 'utf8'})
  if (py.error || py.status !== 0) py = spawnSync('python', ['-c', pyCode, inFile], {encoding: 'utf8'})
  assert(py.status === 0, `python failed: ${py.stderr}`)
  const pyLeaves = JSON.parse(py.stdout.trim())

  assert(jsLeaves.length === pyLeaves.length && jsLeaves.length > 0, `leaf count mismatch: js=${jsLeaves.length} py=${pyLeaves.length}`)
  let mismatches = 0
  for (let i = 0; i < jsLeaves.length; i++) {
    if (JSON.stringify(jsLeaves[i]) !== JSON.stringify(pyLeaves[i])) mismatches++
  }
  assert(mismatches === 0, `leaf order mismatches=${mismatches}`)

  // Also assert UTF-8 byte boundary for 1024 bytes vs JS .length (Unicode "中" = 3 bytes UTF-8, 1 UTF-16 code unit)
  const unicodeLeaf = jsLeaves.find(l => l[1] === 'message')
  assert(unicodeLeaf && unicodeLeaf[2] > 1024 && unicodeLeaf[3] === '1..16KiB', `expected UTF-8 bucket 1..16KiB for 400 CJK chars: ${JSON.stringify(unicodeLeaf)}`)

  console.log(JSON.stringify({
    ok: true,
    synthetic_leaf_count: jsLeaves.length,
    mismatches: 0,
    unicode_utf8_bucket_verified: true,
    key_order_policy: 'canonical_serialized_json_order',
  }))
} finally {
  rmSync(tmp, {recursive: true, force: true})
}

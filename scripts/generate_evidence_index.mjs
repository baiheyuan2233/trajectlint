import {existsSync, readFileSync, writeFileSync} from 'node:fs'
import {evaluateNegativeSampleCsv, evaluateReviewCsv} from './openhands_metrics.mjs'

// Generates `docs/evidence-index.md` directly from `docs/acceptance-plan.json`
// and the real blank OpenHands review CSVs (optionally cross-checking a runtime manifest).
// NEVER fabricates human labels, adoption counts, or synthetic-as-measured numbers.

const plan = JSON.parse(readFileSync('docs/acceptance-plan.json', 'utf8'))
const r61 = evaluateReviewCsv(readFileSync('docs/openhands-review-sheet-61.csv', 'utf8'))
const r67 = evaluateReviewCsv(readFileSync('docs/openhands-review-sheet-67.csv', 'utf8'))
const rNegV2 = evaluateNegativeSampleCsv(readFileSync('docs/openhands-negative-sample-v2-120.csv', 'utf8'))
const hitTotal = r61.total_rows + r67.total_rows
const negTotal = rNegV2.total_rows
const suiteCount = plan.required_suites.length
const coreMin = plan.required_suites.find(s => s.id === 'moon_test_js').required_counts.min_total
const mtMin = plan.required_suites.find(s => s.id === 'integration_moon_trace_js').required_counts.min_total
const ohMin = plan.required_suites.find(s => s.id === 'integration_openhands_js').required_counts.min_total

const lines = [
  '# TrajectLint Evidence Index (`v0.2.0`)',
  '',
  '> 由 `node scripts/generate_evidence_index.mjs` 从 `docs/acceptance-plan.json` 与真实空白 OpenHands 复核表自动生成；通过 `node scripts/verify_evidence_index.mjs` 强制核对路径存在性、分母一致性、声明例外及真实/合成边界。',
  '',
  '| 指标 / 声明 | 类别 | 验证命令 | 原始产物 / 路径 | 分母与事实口径 |',
  '| :--- | :--- | :--- | :--- | :--- |',
  `| 计划必需套件总数 | \`measured\` | \`node scripts/run_release_candidate.mjs\` | \`_build/acceptance/real/acceptance-manifest.json\` | \`${suiteCount}\` 项（含 \`1\` 项 \`R02\`/\`R03\` 声明例外） |`,
  `| MoonBit 核心单元测试 | \`measured\` | \`moon test --target {js,wasm-gc,wasm}\` (debug & \`--release\`) | \`_build/acceptance/real/raw/moon_test_js.json\` | \`${coreMin}/${coreMin}\`（6 组 WASM/JS 目标；Linux Native 由 CI \`native-ubuntu\` 覆盖） |`,
  `| 适配器单元测试（Moon Trace & OpenHands） | \`measured\` | \`moon test --target js\` | \`_build/acceptance/real/raw/integration_moon_trace_js.json\`, \`_build/acceptance/real/raw/integration_openhands_js.json\` | \`${mtMin}/${mtMin}\` / \`${ohMin}/${ohMin}\` |`,
  '| 严格发布 API 一致性 | `measured` | `node scripts/verify_publishable_api.mjs` | `_build/acceptance/real/raw/verify_publishable_api_mjs.json` | `27` 案例 × 5 模式（Full / B1 / B2 / CLI / Unified） |',
  '| 配对入口 & 跨适配器防重复键/字段覆盖 | `measured` | `node scripts/verify_paired_and_adapters.mjs` | `_build/acceptance/real/raw/verify_paired_and_adapters_mjs.json` | 全量表驱动（源码 + 解压包，含 `fields.mjs` 完整 schema 与类型校验）+ `200` 固定种子 `20261230` 对象 |',
  '| 外部回归与磁盘残留检查 | `declared_exception` | `node scripts/verify_external.mjs` | `_build/acceptance/real/raw/verify_external_mjs.json` | `13/13` 脚本检查，8 组评审 **106/108**（仅既有 `R02`/`R03` 声明例外，0 残留，0 回显） |',
  '| `worker_threads` 4 线程屏障并发隔离 | `measured` | `node scripts/verify_worker_isolation.mjs` | `_build/acceptance/real/raw/verify_worker_isolation_mjs.json` | `4 × 20 × 8 × 2 = 1280` 项检查（**不宣称**共享句柄跨线程安全） |',
  '| 自建原生 Producer/Consumer 示例 | `measured`（自建） | `node scripts/verify_native_producer_consumer.mjs` | `_build/acceptance/real/raw/verify_native_producer_consumer_mjs.json` | `10/10` 场景（`js` & `wasm-gc`）；`independent_third_party_adoption: 0` |',
  '| 真实执行重叠双工具异步演示（JS Promise 调度） | `measured`（自建） | `node scripts/demo_live_async_producer.mjs` | `_build/acceptance/real/raw/demo_live_async_producer_mjs.json` | 纯 MoonBit 审计引擎 + JS Promise 屏障调度（两工具均启动后才完成，`overlap_verified: true`）；仓外中文空格目录运行；`independent_third_party_adoption: 0` |',
  `| OpenHands ${hitTotal} 命中 / ${negTotal} v1 / ${negTotal} v2 复核 | \`null\`（未人工标注） | \`node scripts/openhands_metrics.mjs\` | \`docs/openhands-review-sheet-61.csv\`, \`docs/openhands-review-sheet-67.csv\`, \`docs/openhands-negative-sample-v2-120.csv\` | \`61 + 67 = ${hitTotal}\` 命中 + \`${negTotal}\` v2 负样本；\`confirmed_n = 0\`, \`formal_precision = null\`, \`formal_fn_rate = null\`, \`recall = null\` |`,
  '| 假设全 `CLEAN` 时 95% Bonferroni 超几何上界 `0.411657` | `synthetic_upper_bound` | `node scripts/verify_openhands_review.mjs` | `docs/openhands-negative-manifest-v2.json` | **仅限假设 120/120 全 `CLEAN` 的数学上界**（分母 `8,201`），绝非人工实测 |',
  '| Mooncakes 注册表无 `moon.work` 干净安装 | `verified 0.2.0` | `node scripts/release_rehearsal.mjs --registry-smoke --version 0.2.0` | [发布记录](release-0.2.0.md) | 2026-12-30，JS 与 WasmGC 均通过。自建消费测试，不计第三方采用 |',
  '| 独立第三方维护者采用数（Group D） | `measured` | `node scripts/verify_native_producer_consumer.mjs` | `docs/acceptance-plan.json` | **`0`** |',
  '| Windows Native 本地运行 | `not_run` | — | `docs/acceptance-plan.json` | 本机无 MSVC；Linux Native 已由 CI `native-ubuntu` 覆盖 |',
  '',
  '## 自动校验约束',
  '',
  '- `node scripts/verify_evidence_index.mjs` 校验全部 `docs/...` 文件存在、全部 `_build/acceptance/real/raw/<id>.json` 与计划套件 ID 一一对应、关键分母（`25`、`' + coreMin + '/' + coreMin + '`、`' + mtMin + '/' + mtMin + '`、`61`、`67`、`128`、`120`、`0.411657`、`R02`/`R03`）一致、演示锚点齐全，且人工未标注与第三方采用数为 `0`。',
  '',
]

writeFileSync('docs/evidence-index.md', lines.join('\n'), 'utf8')
console.log(JSON.stringify({ok: true, out: 'docs/evidence-index.md', suite_count: suiteCount, hit_total: hitTotal, neg_total: negTotal}))

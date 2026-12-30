# TrajectLint Evidence Index (`v0.2.0`)

本索引把项目公开文档中的每一个关键数字绑定到**具体命令、原始 JSON 路径、分母与诚实状态分类**（禁止将合成上界写成人工实测、将声明例外隐藏为无例外通过、或将自建消费工程虚增为第三方采用）。

| 指标 / 声明 | 类别 | 验证命令 | 原始产物 / 字段 | 分母与口径 |
| :--- | :--- | :--- | :--- | :--- |
| MoonBit 核心单元测试 | `measured` | `moon test --target {js,wasm-gc,wasm}` (debug & `--release`) | `_build/acceptance/real/raw/moon_test_js.json` (`counts.passed/total`) | `75/75`（6 组 WASM/JS 目标；Linux Native 由 CI `native-ubuntu` 覆盖） |
| 适配器单元测试（Moon Trace & OpenHands） | `measured` | `moon test --target js` (`integration/moon_trace`, `integration/openhands`) | `_build/acceptance/real/raw/integration_*.json` | 各 `84/84` |
| 严格发布 API 一致性 | `measured` | `node scripts/verify_publishable_api.mjs` | `_build/acceptance/real/raw/verify_publishable_api_mjs.json` (`counts.cases_passed`) | `27` 案例 × 5 模式（Full / B1 / B2 / CLI / Unified） |
| 配对入口 & 跨适配器防重复键回归 | `measured` | `node scripts/verify_paired_and_adapters.mjs` | `_build/acceptance/real/raw/verify_paired_and_adapters_mjs.json` | `60` 表驱动检查（源码 + 解压包）+ `200` 固定种子 `20261230` 对象 |
| 外部回归与磁盘残留检查 | `declared_exception` | `node scripts/verify_external.mjs` | `_build/acceptance/real/raw/verify_external_mjs.json` | `13/13` 脚本检查，8 组评审 **106/108**（仅既有 `R02`/`R03` 声明例外，0 残留，0 回显） |
| `worker_threads` 4 线程屏障并发隔离 | `measured` | `node scripts/verify_worker_isolation.mjs` | `_build/acceptance/real/raw/verify_worker_isolation_mjs.json` | 4 worker × 20 轮 × 8 案例 × 2 会话 = `1,280` 项检查（**不宣称**任意线程共享句柄安全） |
| 自建原生 Producer/Consumer 示例 | `measured`（自建） | `node scripts/verify_native_producer_consumer.mjs` | `_build/acceptance/real/raw/verify_native_producer_consumer_mjs.json` | `10/10` 场景（`js` & `wasm-gc`）；`independent_third_party_adoption: 0` |
| 真实双工具异步屏障演示（仓外中文空格目录） | `measured`（自建） | `node scripts/demo_live_async_producer.mjs` | `_build/acceptance/real/raw/demo_live_async_producer_mjs.json` | 迟交 `0/GO -> 1/HOLD (R08-FUTURE-EVIDENCE)`，调度修正 `0/GO`，重复键 `2/ERR`；`independent_third_party_adoption: 0` |
| OpenHands 128 命中 / 120 v1 / 120 v2 复核 | `null`（未人工标注） | `node scripts/openhands_metrics.mjs` | `docs/openhands-review-sheet-{61,67}.csv`, `docs/openhands-negative-sample-v2-120.csv` | `confirmed_n = 0`, `stratified_weighted_precision = null`, `formal_fn_rate = null`, `recall = null` |
| 假设全 `CLEAN` 时 95% Bonferroni 超几何上界 `0.411657` | `synthetic_upper_bound` | `node scripts/verify_openhands_review.mjs` / `ci-check.py` | `v2_all_clean_ci95` (`[0, 0.411657]`) | **仅限假设 120/120 全 `CLEAN` 的数学上界**（分母 `8,201`），绝非人工实测 |
| Mooncakes 注册表无 `moon.work` 干净安装 | `not_run` | `node scripts/release_rehearsal.mjs --registry-smoke --version 0.2.0` | `release_rehearsal.mjs` (`registry_install: "not_run"`) | 须维护者自行完成 `moon login` / `moon publish` 后执行 |
| 独立第三方维护者采用数（Group D） | `measured` | `verify_native_producer_consumer.mjs` / `demo_live_async_producer.mjs` | `independent_third_party_adoption` | **`0`** |
| Windows Native 本地运行 | `not_run` | — | `docs/acceptance-plan.json` (`external_or_manual_backlog`) | 本机无 MSVC；Linux Native 已由 CI `native-ubuntu` 覆盖 |

## 校验约束

运行 `node scripts/verify_evidence_index.mjs` 强制核查：
1. `docs/evidence-index.md` 必须存在且显式区分 `synthetic_upper_bound`、`declared_exception`、`not_run`、`null` 与 `independent_third_party_adoption: 0`；
2. 人工审核 CSV 必须保持 `confirmed_n = 0` 与全部形式化估计为 `null`；
3. 内置阴性自测验证：旧 SHA、例外隐藏为通过、合成上界写成实测、第三方采用 > 0、非空人工标签全部报错拒绝。

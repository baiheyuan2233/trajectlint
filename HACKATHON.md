# trajectlint · MoonBit 黑客松申报与验收标准

适用范围为 2026 年 12 月新生态项目方向。2026-12-29 核对了[《MoonBit 黑客松大赛章程》](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd)（飞书页面标注 12 月 10 日修改）及[十二月赛事官网](https://moonbitlang.github.io/Hackathon2026/)。本页供项目内部核对，不能作为项目申报书提交。

**判定方法**　分开报告申报准备、完成验收准备、季度自评和产品发布。每项记录「已核实 / 未满足 / 待核验 / 不适用」、证据、日期、提交 SHA 或发布版本。不适用须说明理由。必需项未满足或缺少证据时，不得宣称该阶段已准备完毕。主办方的审核结果以正式通知为准。产品输出的 GO 只针对被扫描的数据。

## 1. 申报前

依据[章程 §3–4](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#doxcnvWTvPQ5F1ZAClCUD98EoBd)、[§5.1 阶段一](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#doxcnVzdeyiFXRUjuZCelRf30fh)及官网参赛必读。

- [ ] 确认赛道、参赛人和本期新增工作。个人或不超过 3 人的团队，由代表统一申报。§3.2 对项目数使用“原则上”表述，按当期问卷核对，勿拆项目凑数。
- [ ] 在 [Mooncakes](https://mooncakes.io/) 或赛事助手查询重合项目。记录检索日期、词、相近包链接、维护情况与功能差异。若已有成熟同类，先考虑参与维护；按 §5.1 的严格口径，未排除重复前不声称生态空白。如确有必要另建，依 §4.1 说明理由并向赛方核实。
- [ ] **申报书由参赛者本人撰写，Markdown 一页以内，至少 3 个完整预期场景。** 包含名称、简介、方向及通用性、场景、拟交付核心功能、原创或参考性质。移植须注明原项目名称、链接、许可证。准备公开仓库地址。逐个场景核对使用者、输入、动作、结果与失败边界，避免同一案例换名重复。
- [ ] 说明现实需求、现有替代方案、为什么选此技术路径、交付范围及明确不做的内容。区分已实现、拟实现和未验证。章程允许 AI 辅助工程开发、测试及一般文档。申报书适用专门的人工撰写条款，AI 仅作事实核查和问题提示。作者能解释技术决策、AI 贡献与验证结果。
- [ ] 按当期飞书问卷和赛事群通知核对模板、截止时间、报名回执及初审结果。加入赛事交流群，按官网要求将群昵称改为 GitHub ID。个人材料和通知邮件留在私有记录中。

## 2. 申请完成支持的九项要求

来源为[章程 §5.1 阶段三](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#doxcnhJF38hpDWBd4wNdweX6J5b)。右列为本项目的举证方法。每次提交验收前按最终 SHA 重查，不能沿用旧版结果。

| 序号 | 官方要求摘要 | trajectlint 核对证据 |
|---|---|---|
| 1 | 主要实现语言为 MoonBit | 展示解析、扫描、审计、报告的 .mbt 实现，注明 Node CLI 和 JS 桥接职责 |
| 2 | 公开 GitHub 仓库，历史清晰 | 无凭据检出目标 SHA，核对完整源文件、提交、Issues、PR 与更新记录 |
| 3 | 源码结构清楚，完成声明的核心功能 | 对照申报承诺列出源码入口、输入输出、验证结果和偏差 |
| 4 | README 可复现 | 从空目录按说明安装、构建、调用，核实目标、用法和运行示例 |
| 5 | CI 覆盖检查、构建、测试 | 保存同一 SHA 的工作流及成功日志，确认确实生成 JS bridge 并测试对外入口 |
| 6 | 至少一个可运行示例 | 用 examples/demo.jsonl 演示首次审计、脱敏、复查及文件写入条件 |
| 7 | 测试覆盖核心路径 | 对照每项核心功能提供正常、错误和边界测试，检查实际输出 |
| 8 | **发布至 mooncakes.io** | 记录包页、版本、对应提交，并在干净消费项目中安装调用。仓库地址不能证明已发布 |
| 9 | OSI 认可许可及第三方合规 | 核对 LICENSE、moon.mod、第三方依赖、移植与参考声明，见下节 |

## 3. 开源与诚信

依据[§6 基础激励限制](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#NPxvdCw96okOpoxRqvCcRud8nx8)、[§7 提交要求](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#doxcns76oTzE8vI3q5F8Gohxgme)、[§9–10 违规与附则](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#doxcncBJhwEV1HN5MBv2Jy0a1We)。

- 公开完整源码、README 和真实的开发历史。保留本期的增量证据。不得重复报送无新增价值的成果、虚构经历、拆分或制造空提交、隐瞒来源、抄袭或提交无法解释的机械生成内容。
- 参考或移植须披露原项目名称、网址、许可和使用范围。核实外部脚本、依赖、生成代码、测试数据和示例来源与授权。不得混入未授权的私有或商业代码、恶意功能、后门或明显安全风险。
- 参赛者阅读章程后自行报名，注意保留署名的展示及推广条款。核对贡献归属、参赛信息和必要的授权证明，公开材料不得包含真实凭据或私人轨迹。

## 4. 季度评审参考

[章程 §4.3](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#C0PHdIt3uozTahxlJvnc7rmcnrg)明确标为 8、9、10 月。官网将 12 月归入 11 月至次年 1 月赛季度。以下仅沿用历史量表做内部自评，不能称为本季度已确认权重。每项给出证据和不足，缺证据不自动给分。新项目通过验收后纳入季度评选范围，不等于已入围或获奖。既有项目单独申报须由主要贡献者本人参加并证明本期增量。

| 维度 | 历史分值 | 重点展示 |
|---|---:|---|
| 工程深度与实现强度 | 25 | 用非内置输入走完整流程，说明失败行为、范围变更和未完成项 |
| 技术贡献与攻关 | 25 | 解释 MoonBit 数据建模、区间替换、上下文歧义、复杂度和方案取舍 |
| 生态增量 | 25 | 提供相近包和可比外部基线、消费端复用实例、实测改进或独立用户反馈 |
| 开发与验证能力 | 25 | 展示从真实失败到修复、跨版本回归、自动化验证、基准和 AI 结果复核的记录 |

## 5. 项目自定的发布检查

以下是本项目对隐私工具的额外要求。赛事没有规定这些命令、测试数量或本项目的 GO 分数。不要用单元测试通过率代替真实数据表现。

1. 对候选提交做干净检出，记录工具版本与 SHA。运行下列命令，逐项记录退出码。对每个 review 脚本读取 JSON 中的 pass、written、residual、echo 及实际文件内容，不能只看脚本是否退出 0。
2. 对四类敏感信息覆盖消息、工具正文、错误、URL 和未解决事项。无可靠边界时 HOLD 且不写出。敏感标记残留、报告回显、非隐私阻断被清除、嵌套 JSON 键名碰撞或结构损坏都阻断发布。保持既有输入文件不变。
3. 单列误伤、漏检和可接受的政策差异。修复前后使用相同案例，禁止为过测更改标签。自建样本、调参集、独立验证和真实反馈分开报告。未验证的后端、OTLP 未审计范围及限制必须明示。
4. 复核上轮 followup-13.mjs 的数字值、混合数组、未闭合容器、嵌套对象键名、日志 URL 与 Bearer 反例。脚本不在候选提交时标记证据缺失，不得当作已通过。主办方验收与隐私发布分别判定。

```sh
git rev-parse HEAD
moon version
node --version
moon check --deny-warn
moon build --target js
moon test --target wasm-gc
moon test --target js
moon test --target wasm-gc --release
moon test --target js --release
node --test cli.test.mjs
node evaluate.mjs --dev
node evaluate.mjs
node review/boundary-23.mjs
node review/check-0c2d594.mjs
node review/extra-47496d3.mjs
node review/new-13.mjs
node review/followup-13.mjs
```

## 6. v0.3 开发分支增量核对（未覆盖 Mooncakes 0.2.0）

- 因果依赖图与根因定位：`causal_graph.mbt`、`causal_analysis.mbt`、`root_cause.mbt`、`scripts/verify_causal.mjs`
- 最小故障复现引擎：`dependency_slice.mbt`、`minimizer.mbt`、`scripts/verify_minimizer.mjs`
- 7 类反事实策略对照与 Pareto 前沿：`wait_replay.mbt`、`scripts/verify_policy_lab.mjs`
- 五页离线 WasmGC 诊断工作台：`scripts/build_lab.mjs`、`scripts/verify_workbench.mjs`
- 纯 MoonBit 轨迹采集 SDK 与独立评测：`recorder.mbt`、`scripts/eval_fault_diagnosis.mjs`、`docs/v0.3-architecture.md`
- 真实声明：`moon.mod` 维持 `0.2.0` 不覆盖已发布版本；`independent_third_party_adoption = 0`。

## 6. 当前发布候选状态快照（`review-1987b75` 发布前最终收口）

- **已实测**：`moon test` 核心 `75/75`（6 组 WASM/JS 目标；Linux Native 由 CI 覆盖）、适配器 `moon_trace` `84/84` & `openhands` `84/84`、`verify_paired_and_adapters` `104` 表驱动（含 `fields.mjs` 18 例完整 schema/类型/隐私覆盖，源码与解压包完全一致）+ `200` 随机对象（0 误放行、0 回显）、`verify_publishable_api` `27/27`、`verify_worker_isolation` `4 × 20 × 8 × 2 = 1,280` 项检查、`verify_native_producer_consumer` `10/10`（纯 MoonBit 自建工程）、`demo_live_async_producer`（纯 MoonBit 引擎 + JS Promise 启动屏障真实重叠调度，`overlap_verified: true`，仓外中文空格目录运行）、`verify_evidence_index`（自动生成 + 8 项阴性自测含 `lostLinks`/`changedNumbers`/`removedDemo`）、`verify_acceptance_generator` `36/36`（含全部 7 项 `counts.py` 严格整数/归档大小/worker 乘积/嵌套演示断言）、`verify_scale_curve_gate` `13` 故障 + `4` Oracle、`verify_openhands_review` `35/35`（精确 `BigInt` 超几何 95% CI，12,300 区间 `0` 边界差异）。CI 已拆出独立 `canonical-cli-build` Linux 作业供 6 项 CLI 矩阵并行消费，并设 `release-gate` 汇总 `check`（含 macOS）、`native-ubuntu` 与全部 6 项矩阵。详见 [docs/evidence-index.md](docs/evidence-index.md)。
- **未运行 / 未完成**：`moon publish` 与注册表无 `moon.work` 干净安装冒烟（`registry_install: "not_run"`）、Windows Native（无 MSVC）、OpenHands 人工双审（`128` 命中 + `120` v1 + `120` v2 全部空白，`confirmed_n=0`、`formal_precision=null`、`formal_fn_rate=null`、`recall=null`）。
- **外部采用边界**：独立第三方维护者采用数仍为 **`0`**；赛事申报书由参赛者本人独立撰写。

## 6. 复核记录格式

每次记录候选 SHA、包版本、核对日期、当期规则链接。按「阶段 / 条款 / 状态 / 证据位置 / 缺口与处理人」逐项填写。报名与验收日期以当期公告为准，不套用章程 §8 的旧月份。新通知明确变更时记录日期、链接和受影响条款，未确认的冲突保持待核验。

### 初次核对 · 2026-12-29 · 4ed25cd

以下为历史快照，后续版本须重查。申报书和私有材料不随仓库公开。

| 阶段 | 状态 | 依据及下一步 |
|---|---|---|
| 申报 | 未满足 | 现有参考材料仅含一个完整场景，且测试数字过时。由作者本人核实并撰写。Mooncakes 查重记录待核验 |
| 验收 1、2、6、7 | 待核验 | 公开仓库可干净检出，MoonBit 核心两后端各 45 项、CLI 6 项通过。另核对承诺范围及开发过程记录 |
| 验收 3、4、5 | 待核验 | 对照最终承诺复跑 README。现有工作流有检查和测试，尚需目标 SHA 的构建日志及 CLI 验证证据 |
| 验收 8、9 | 待核验 | 尚未核实已发布包及可安装版本。仓库标注 Apache-2.0，需逐项核对外部脚本与数据来源 |
| 产品发布 | 未满足 | 目标提交只包含四组外部脚本。第五组在独立复测中 6/13 通过，存在测试值写出及嵌套结构破坏，修复后按同一组脚本复核 |

### Phase 1 复核 · 2026-12-29 · v0.2.0（本地提交前快照）

本轮基线提交为公开 `d1bd81c`；修复后最终 SHA 以本节之后 `git rev-parse HEAD` 与干净克隆复测报告为准。本表仅记录实测证据，不声称已达到官方获奖线（内部冲刺目标 90/100）。

| 阶段 / 条款 | 状态 | 证据位置 | 缺口与处理人 |
|---|---|---|---|
| 申报准备 | 未满足 | 本仓库 `HACKATHON.md` §1、`README.md` | 正式一页 Markdown 申报书（含 ≥3 完整场景）、Mooncakes 查重与赛事群回执须由参赛者本人完成核验与撰写 |
| 验收 1 主要语言 | 已核实 | 核心 `*.mbt` 零外部依赖；`cmd/bridge` 与 `cli.mjs` 负责 JS 桥与文件/OTLP 投影 | 无 |
| 验收 2 公开仓库与历史 | 待核验 | 本地已保留真实 TDD 先红后绿及分步修复提交 | 推送至远端 GitHub 公开仓库及跨日期持续维护记录由维护者确认 |
| 验收 3 核心功能与结构 | 已核实（Phase 1）/ 规划中（Phase 2） | `scanner.mbt` 关闭 `quarter14` 三项漏检（`partial-mask`、`escaped-key`、`short-pin`）；`docs/answer-level-evidence-provenance.md` 完成 Phase 2 设计 | Phase 2 回答级证据追溯代码尚未实现；对照最终正式申报书逐条复核 |
| 验收 4 README 与复现 | 已核实 | `README.md`、`moon.mod`、`cmd/main/main.mbt` 统一为 `v0.2.0` 与 1-based 定位规则，明确区分已实现/规划中/未发布 | Mooncakes 发布后需补充空目录 `moon add` 复测命令与截图 |
| 验收 5 CI 覆盖 | 已核实（本地等效）/ 待核验（远端运行） | `.github/workflows/stable_check.yml` 覆盖 3 目标 debug+release、显式 JS 桥构建、演示、`cli.test.mjs`、`scripts/verify_external.mjs`（读取 JSON `pass`/`residual`/`echo`）、`moon package --list` 及 `integration/consumer` | 待推送至 GitHub 获取远端矩阵绿色日志 |
| 验收 6 可运行示例 | 已核实 | `moon run cmd/main --target js`、`examples/demo.jsonl` 落盘复查 `HOLD -> GO` 且保留 `Section 5.3.2.1` | OTLP 示例为手工构造，未在生产导出上验证 |
| 验收 7 核心测试 | 已核实 | `wasm-gc`/`js`/`wasm`（debug + release）均 51/51；`cli.test.mjs` 9/9；`evaluate.mjs` dev/holdout 0 漏检/0 残留/0 误伤；外部 7 组 `review/*.mjs` 合计 91/93（含 `spacing84.mjs` 6/6，仅 `R02`、`R03` 声明保守误伤，0 残留 0 回显） | Native Windows MinGW 运行时报错未验证；缺少独立真实连续日志盲测 |
| 验收 8 Mooncakes 发布 | **未满足** | `moon package --list` 成功生成 `_build/publish/baiheyuan2233-trajectlint-0.2.0.zip`（86,681 B）；`moon whoami` 返回 `Not logged in`；`moon publish --dry-run` 报错需登录；`moon search baiheyuan2233` 未见 `trajectlint` | **需维护者本人执行 `moon login && moon publish` 后，在独立空目录删除 `moon.work` 执行 `moon add baiheyuan2233/trajectlint@0.2.0` 复测** |
| 验收 9 开源与授权 | 已核实（本仓）/ 待核验（外部） | `LICENSE` 与 `moon.mod` 均为 `Apache-2.0`；`README.md` 声明 `review/*.mjs` 合成脚本来源、外部依赖 `moon_scrub@0.5.2`/`mooneval@0.2.2` 未打包源码及与 `TraceCheck` 边界 | 若后续引入真实外部日志评测，须先取得数据使用许可 |
| 三库联合集成 | 已核实（本地 workspace） | `integration/` 在 `js` 与 `wasm-gc` 上跑通 5 场景（`valid` 放行，`late`/`missing`/`wrong_step`/`both` 拦截） | 当前通过 `integration/moon.work` 引用本地 `..`，不代表已从 Mooncakes 安装或存在第三方采用 |
| 产品隐私门禁 | 已核实（当前回归集） | `quarter14.mjs` 由 `d1bd81c` 的 11/14 提升至 **14/14**，三项残留全部归零；未闭合转义键 JSON 保守 `HOLD` 不写出 | 双重转义 JSON、编码/拆分凭据、IPv6、非 JSON 结构格式、外层未闭合容器等盲区仍存在，测试通过不等于形式化匿名化证明 |

### 历史季度评分框架自评（内部参考，非官方获奖线）

| 维度 | 参考上限 | 当前重点证据 | 主要缺口 |
|---|---:|---|---|
| 工程深度与实现强度 | 25 | 统一扫描/脱敏/阻断管线、三项真实写出漏检闭环、`verify_external.mjs` 与三库联合门禁 | Phase 2 尚未编码；缺少大规模内存/性能压测 |
| 技术贡献与攻关 | 25 | RFC 8259 键名解码（含代理对）、递归 JSON 值解析、精确占位符、回答级证据追溯与三态真值设计 | 需补充自研解析与外部库组合的定量取舍说明 |
| 生态增量 | 25 | `integration/` 联合消费示例；明确与 `TraceCheck` 非重叠边界 | 未发布 Mooncakes；暂无独立第三方项目真实采用与反馈 |
| 开发与验证能力 | 25 | TDD 失败-修复-复验全记录；CI 门禁解析结构化 JSON 结果并验磁盘文件；文档/版本/定位规则一致 | 缺少独立盲测数据与远端 GitHub Actions 绿色运行记录 |

### Phase 2 复核 · 2026-12-29 · 回答级证据追溯上线（本地提交前快照）

- **Phase 1 远端 CI**：提交 `6513085` 已推送至 GitHub，Run [`52547797937`](https://github.com/baiheyuan2233/trajectlint/actions/runs/52547797937) 中 `ubuntu-latest` 与 `windows-latest` 已全部 15/15 步骤成功，`macos-latest` 核查状态详见最终汇报。
- **Phase 2 实现状态**：纯 MoonBit `provenance.mbt` 已实现并行增量数据模型（`ToolCall`/`Turn`/`Trajectory`/`AuditConfig`/`AuditReport` 零改动，`integration/consumer/main.mbt` 零修改通过 `js` 与 `wasm-gc`）、`R05-STATUS-CONFLICT` 优化至 $O(C)$、跨轮未来证据拦截（`R08-FUTURE-EVIDENCE`）、异步生命周期、合法并行、显式 `retry_of` DAG 环检测与记忆化恢复、隐式有序回退、严格模式 `P0` 三态阻断、报告零回显与 `cli.mjs --provenance` / `--provenance-strict`。
- **测试与基准**：MoonBit **57/57**（6 目标）、CLI **10/10**、`scripts/verify_external.mjs` **12/12 PASS**（91/93 外部回归）；`scripts/bench_provenance.mjs` 实测 100/1,000/5,000 条严格模式分别 `69.93 / 505.64 / 2,122.55 ms`。
- **仍未完成**：Mooncakes 正式发布（待登录/授权后执行）、独立第三方项目真实采用与真实连续日志盲测、Native Windows MinGW 验证。

### 发布前复核 · 2026-12-30 · 响应 `review-28dfc2e`

- **三态统计修复**：`provenance.mbt` 增加 `lifecycle_invalid`，修复 `explicit-sync-equal` 虽 `HOLD` 但计入 `verified_citations=2` 的缺陷，现为 `total=2, verified=1, unverifiable=0, failed=1, HOLD, disk=false`。
- **回归扩展**：`review-28dfc2e` 新增 12 例已全部作为有断言 CLI 测试纳入 `cli.test.mjs`（**11/11**）并在 `provenance_test.mbt` 补充对应单测与最小新接口消费测试（MoonBit **63/63**）。
- **兼容性与打包**：独立复现 `compat.mbt` 的 `Error [0011]` 与 `Error [4044]`，已删除 README 中“100% 源码兼容”表述并补充迁移说明；新增 `.moonignore` 排除嵌套 `integration/` 及开发脚本，发布归档解压至独立目录可自包含通过检查与测试。
- **60 秒演示与生态调研**：新增 `scripts/demo_60s.mjs`（5 拍全部自检通过）与 `docs/ecosystem-adoption-plan.md`（公开仓调研与 `moon-trace` 离线适配协议；当前无外部采用记录）。
- **Mooncakes 状态**：`moon view baiheyuan2233/trajectlint` 返回 404（版本空闲），本机 `moon whoami` 为 `Not logged in`，未执行 `moon publish`。

### 夜间自主冲刺与发布彩排 · 2026-12-30 · 响应 `review-6367f79`（基线 `6367f79`）

以下为相对 `6367f79` 的真实增量与复核记录（未执行 `moon login` / `moon publish`，未联系外部项目，未虚构外部采用）：

- **P0 默认邮箱域名豁免修复**：`scanner.mbt` 中 `find_email_leaks` 与 `redact_sensitive` 默认仅豁免 RFC 2606 示例域名（`example.com`、`example.org`、`example.net`），关闭真实组织域名（`ietf.org`、`w3.org`）的默认豁免与原样落盘。`review-6367f79/policy.mjs` 验证 `ietf.org`/`w3.org` 由修复前 `GO / retained=true` 转为 `HOLD -> GO / retained=false`；新增 `review/policy-email.mjs`（**15/15**），`evaluate.mjs` 4 条组织邮箱迁为阳性并增组织 URL 阴性对照。MoonBit 核心单测升至 **65/65**，`verify_external.mjs` 升至 **13/13**（8 组外部回归 **106/108**，仅 `R02`/`R03` 声明保守误伤）。
- **P1 归档断言、README 对齐与真实三库 60s 演示**：新增 `scripts/verify_package.mjs`（校验 9 项必需文件与 0 项禁止文件，并在无 `moon.work` 独立解压目录跑通 `moon check --deny-warn` 与双后端 `moon test`）；`README.md` 如实修正 `cmd/bridge`/`cmd/main` 位于归档内而 `cli.mjs` 不在归档内。修正 `scripts/demo_60s.mjs` 口径并新增纯 MoonBit `integration/demo_60s/`（真实调用 `moon_scrub@0.5.2` + `mooneval@0.2.2` + `trajectlint@0.2.0`，双后端通过）。
- **Moon Trace 离线适配器与冻结评测管线**：基于 `review-6367f79/batch.jsonl`（SHA256 `e64dc4031a9198f650f635f36cba52f304d4fb3935c3b7298c964dcc518cb153`）构建零外部依赖的纯 MoonBit `integration/moon_trace/`（**69/69** 单测，双后端 `js`/`wasm-gc` 通过），新增 `scripts/run_moon_trace_eval.mjs`（Group A 32 轨迹基线 + 8 项 Group B 变体 + 4 项 sidecar 对照）与 `docs/eval-manifest.json` + `scripts/eval_pipeline.mjs`（严格分离 **A/B/C/D**，如实披露 `C=0`、`D=0`）。
- **隔离基准、Native CI 与发布清单**：`scripts/bench_provenance.mjs` 升级为每规模独立新子进程并覆盖 Debug/Release（100–10,000 条 + 单条 2,000 调用 + CLI 端到端 100/1,000 条），`js-release-bridge` 10,000 条（60,000 调用/引用）中位耗时 `3,112.61 ms`（`8.69 MiB/s`，`592,540 KiB` RSS）。`.github/workflows/stable_check.yml` 新增独立 `native-ubuntu` 任务（保留 `macos-latest` 矩阵）。发布停止门禁见 `docs/release-checklist.md`。

### 独立复核收口 · 2026-12-30 · 响应 `review-fc266b7`（基线 `fc266b7`）

- **Stage 1（`2fb9acd`）— Moon Trace 安全与发布判定封口**：修复 `metadata.api_key` 键值上下文丢失、扩展字段、畸形 `events`/`error_message`、未知/缺失状态、缺 `start_time_ms`、多根、空输入与重复 `trace_id` 放行 `publishable=true` 的 11 项问题；`Running`/缺结束/`Skipped` 均显式标未完成/跳过并禁止发布。`verify_moon_trace_cases.mjs`（24/24）与 `integration/moon_trace`（**70/70**，`js` & `wasm-gc`）全通过，干净 `clean` 对照保持 `GO/GO/publishable=true`。
- **Stage 2（`b817f64`）— 真实作用域验证、真实 Trace+Sidecar 配对与逐行混合评测管线**：移除硬编码 `false_cross_trace_dups=0`，实测 `scoped_mapping` 双向映射（32 条 / 64 唯一作用域 ID / 2 个跨轨迹复用 ID / `reverse_mapping_verified=true`）；新增 `audit_moon_trace_with_sidecar` 绑定真实 Trace 与显式 sidecar（6 项同 sidecar 对照全通过，防止跨轨迹同名 span 串线）；重写 `scripts/eval_pipeline.mjs` 逐行分类审计 `mixed.jsonl`（不再整批失效）、解析真实 `verify_external` `observed_residual_count=0`/`observed_echo_count=0`（8 组 / 108 行）、只读写盘字段置 `null` 并增 `--require-external-coverage`。
- **Stage 3（`fb19691`）— 公开真实 OpenHands 集团 C 只读适配器与第二套 60s 演示**：新增纯 MoonBit `integration/openhands`（**74/74**，`js` & `wasm-gc`），拆分 `scripts/fetch_openhands_window.py`（匿名内存管道，禁写仓内）与 `scripts/audit_openhands.mjs`；实测 `OpenHands/openhands-feedback`（MIT，`facf45600d625510b98222ec584a8c9ac59272a2`，`train 0..31`，`canonical_sha256=aff51a5d9358292c62f3674b578e8b5fdc7092caf23aee130ba9745bbc598a4a`）32 行 / 1,902 事件 / 87.4 MB，在 `16 KiB / 160 KiB / 6 MiB` 下依次命中 `68 / 100 / 136` 个字符串（`non_idempotent=0`，`with_timezone=0 / with_citations=0 / with_delivery=0 -> unavailable`）。仅提交聚合统计 [`docs/openhands-group-c-summary.json`](docs/openhands-group-c-summary.json)，零原始数据入库；明确区分自然规则命中（136）与已人工确认泄漏（0）及独立采用（0）。新增第二套 60s 演示 `scripts/demo_60s_real_world.mjs`。
- **Stage 4 — 性能优化与归档校验**：完成单次 `@json.parse`、共享 `Array[Char]` 与非 `collect()` 按行切片优化（核心 **65/65** 零改动）；10,000 条 `js-release-bridge` 耗时 `3,112.61 ms` → **`2,888.48 ms`**（**+7.8%** 吞吐），峰值 RSS `592,540` → `599,548 KiB`；新增 `longfield`（16×160 KiB = `798.67 ms`）。`scripts/verify_package.mjs` 增加逐文件 SHA256 校验（同 `zipcheck.py`）。

### 证据配对封口、流式审计与分层复核工具 · 2026-12-30 · 响应 `review-0e21410`（基线 `0e21410`）

- **Stage 1（`f362180`）— Trace+Sidecar 联合配对封口（18/18 `pair.mjs` + 2 扩展 = 20/20）**：修复零引用/空数组/`null` 引用/混合空引用/早于完成交付（不再被 `max` 掩盖）/数字交付时间/非法预期时间/重复绑定顺序依赖（`two-deliveries` 与 `two-reversed` 字节级一致 `HOLD`）/未知证据角色/源 Trace 结构失效/空输出/`extra-binding`/`bad-turn`；新增 `allow_empty_output` 与 `expected_output_fingerprint` 显式契约，分离 `source_structure_verdict`、`source_privacy_verdict`、`pairing_verdict` 与 `content_verified`。
- **Stage 2（`9f55a24`）— OpenHands 覆盖与计数封口（14/14 `ohprobe.mjs`）**：通过 `is_core_sensitive_key(k)` 修复 `16k-pair` 与 `pair-limit` 敏感键长度边界漏检；扫描键名（`key-contains-email`）与未知扩展字段（`unknown-field`）；修复 `nested-key` 重复计数（`scanned=1, changed=1`）与 `two-citation-forms` 重复计数（`with_citations=1`）；空输入与无字段标 `UNAUDITABLE`；`fetch_openhands_window.py` 人审字段改为 `reviewed_n: 0`、`tp/fp/precision: null`。
- **Stage 3 — 纯 MoonBit 流式增量会话（`stream.mbt` + `cli.mjs --stream`）**：实现 `ProvenanceStreamSession` 与跨批次重复 `call_id` 延迟撤销（**67/67** 三后端、`verify_stream_equivalence.mjs` **5/5** 含第 1/10,000 行冲突验证）；3 轮交替 10k 基准：单次 CLI 子进程峰值降至 **`250,328 KiB`**（较全批 `469,084 KiB` **-46.63%**），连续 6 轮 `stream256` 释放口径为 **`410,616 KiB`（-12.46%）/ `3,910.48 ms`（+31.89%）**——如实记录未同时满足 `-20% RSS / +10% 耗时`。
- **Stage 4 — 分层复核工具、第二公开窗口 `32..63` 与统一 CLI**：纳入 136 项自动分类与 61 条空白分层复核表（[`docs/openhands-labels-0-31.json`](docs/openhands-labels-0-31.json)、[`docs/openhands-review-sheet-61.csv`](docs/openhands-review-sheet-61.csv)），新增 `scripts/openhands_metrics.mjs`（$N_h/n_h$ 加权精度、双人分歧 `pending_adjudication`、拒绝重复/非法枚举；`verify_openhands_review.mjs` **5/5**）与 `scripts/openhands_local_review.py`；冻结并匿名内存扫通第二窗口 `train 32..63`（[`docs/openhands-window-32-63-summary.json`](docs/openhands-window-32-63-summary.json)：`canonical_sha256=0e8b7e2a8bd29e9c4f4134a7a31052a0f0d85ba7a310c3ab0179cfe5a3aad5d6`，32 行 / 2,305 事件 / `162` 变化项，**`human_reviewed_n=0, human_precision=null`**，独立采用 **`0`**）；新增统一只读入口 `scripts/audit_unified.mjs` 并在含空格路径下验证独立解压包。

### 流式等价封口、公平基准、双窗口 128 条清单与离线 CLI 包 · 2026-12-30 · 响应 `review-c282820`（基线 `c282820`）

- **Stage A（`1bdf0ad`）— 18/18 流式等价、错误中毒态与公平 CLI 输入合同**：抽取共享单轨迹核心（`audit_single_trajectory_base` + `audit_single_trajectory_provenance`），实现 B1 紧凑整数索引、不可恢复 `poison()` 错误态、单次 `finish()`、幂等 `abort()`、空首块安全 BOM、`new_base()` 默认流式等价与全部 6 类边延迟撤销；`diff.mjs` 由 9/18 升至 **18/18 `same: true, stable: true`**，`verify_stream_diff.mjs` 固化 18 固定 + 120 随机 + 20 逆序 + 2,100 截断。统一 `cli.mjs` `validateRow`（只读零 `structuredClone`/脱敏；`schema.mjs` 4/4 exit `2`；拒绝 `--stream` 与 `--redact`/`--otlp` 混用），修复 `audit_unified.mjs --sidecar` 源 Trace 隐私 HOLD 不再被配对 GO 掩盖。
- **Stage B（`0ebd30d`）— B1 优化与 B2 双遍精确去重实验**：B1 去除 180k→60k 大 Map 冗余查表（4 对平衡交替 `AB,BA,AB,BA` 实测 `byte:65536` 中位 RSS **-27.50%**、最低 **-42.36%**；中位耗时受双峰波动 `+27.10%`）；B2（`b2_twopass.mbt`，**69/69** 单测含 JSON 转义与强制哈希桶冲突）在含 Pass-1 I/O+扫描的单进程 1+3 次对照中达 **`3,198.35 ms (+9.56%) / 350,776 KiB (-21.96% RSS)`**（零双峰波动）；公平 `cli-bench.mjs` 为 `full 3,961 ms / 340,248 KiB` vs `stream 5,276 ms / 236,980 KiB (-30.35% RSS)`。
- **Stage C（`b215901`）— 双窗口 128 条冻结清单与独立离线 CLI 发行包**：登记 `docs/openhands-review-manifest.json`（`0..31` 61 条 + `32..63` 67 条 = **128 条** + 120 条未变更负抽样计划）；修复 64 位 Windows Python `GetProcessMemoryInfo` 实测 RSS（`31,376 KiB`）；加固 `openhands_metrics.mjs` 强制目录校验与双人确认门禁（`only-one`/`fake-leaf`/跨窗口/改权重全部拒绝，`verify_openhands_review.mjs` **12/12**），加固 `openhands_local_review.py` 校验缓存 SHA 与命中居中摘录。产出独立离线 CLI 归档 `_build/publish/trajectlint-cli-0.2.0.zip`（与 Mooncakes 纯库包严格分离，`verify_cli_bundle.mjs` 外部含空格目录 **9/9** 通过）。
- **Stage D — `.gitattributes` 统一 LF 与双克隆可重复打包**：新增 `.gitattributes` 固定 LF（说明历史 `c282820` 默认 CRLF vs `core.autocrlf=false` LF 归档字节差异来源），`verify_package.mjs` 增零 CRLF 断言与两次连续 `moon package` 哈希一致性校验。

### CJS/ESM 移植、B2 快照绑定、CPU 热点优化与负样本抽样 · 2026-12-30 · 响应 `review-0a7b710`（基线 `0a7b710`）

- **Stage A（`09e4f6e`）— 独立 CLI 跨父项目移植**：发行包桥改用 `.mjs` 并随包附带 `"type": "module"` `package.json`，捆绑模式下禁止回退仓库 `_build/`（缺桥/坏桥返回 stderr JSON + 退出 `2`）；`verify_cli_bundle.mjs` 扩展至中文+空格路径 × `commonjs`/`module`/`none` **36 项矩阵 + 5 项篡改**全通过；新增自建 CommonJS CI 消费示例 `examples/consumer_ci/`（4 种结果：`0/GO`, `1/HOLD`, `1/HOLD`, `2`）。
- **Stage B（`e066929`）— 重复结构键与 128 位快照绑定**：`b2_twopass.mbt` 新增零 `to_array()` `check_no_duplicate_structural_keys`（16 个结构键含 `\uXXXX` 转义等价键），并绑定 Pass-1/Pass-2 128 位快照长度+摘要令牌；`verify_b2_diff.mjs`（18×5 + 4 重复键 + 6 篡改 + 2,100 截断 + 120 随机 + 20 逆序）与 `review-0a7b710/b2diff.mjs`（18/18）全通过。
- **Stage C（`d12a5c1`）— CPU 热点消除与四对平衡双达标**：消除重复 `to_ascii_lower` / `to_array()` 并在 B2 采用 4 路原生 32 位哈希；10k 四对平衡基准中 `full` 耗时 `3,016.24 -> 1,527.52 ms`（**-49.36%**），`B1` **`-7.00%` / `-54.15% RSS`（4/4 对）**，`B2 streaming` **`+6.81%` / `-55.95% RSS`（4/4 对）**；真实子进程 CLI 峰内存降低 **`30.05%`（仓库）/ `30.59%`（独立包）**；5 类压力等价校验 5/5 一致。
- **Stage D — 120 条未变更负样本、独立消费与文档更新**：运行 `sample_openhands_unchanged.mjs` 严格校验 `x-revision` 与两窗口 `canonical_sha256`，生成零原文/零内容哈希的 [`docs/openhands-negative-sample-120.csv`](docs/openhands-negative-sample-120.csv) 与 [`docs/openhands-negative-manifest.json`](docs/openhands-negative-manifest.json)（每窗口 60 条，**`confirmed_n=0, formal_fn_rate=null, recall=null`**；按比例分配下小体量高字节层 `sample_n=0` 已披露）；新增 `verify_standalone_mbt_consumer.mjs`（`js` & `wasm-gc` `GO,HOLD,ERR`）、`demo_controlled_comparison.mjs`（4 组同源受控对照）、跟踪 `integration/consumer/pkg.generated.mbti` 并更新 CI 与 README 首屏。独立第三方维护者采用数仍如实披露为 **`0`**。

### 统一裁决封口、v2 零空层抽样、规模曲线与零仓库离线快速上手 · 2026-12-30 · 响应 `review-a9761f8`（基线 `a9761f8`）

- **Stage A（`c252ca8`）— P0 统一严格验证与全键重复拒绝**：抽出 `trajectlint_validate.mjs`（`cli.mjs` 与 `audit_unified.mjs` 共同导入并随 CLI 包分发），在 `b2_twopass.mbt` 将重复键校验从 16 个结构键扩为**同一对象内全部解码键**（小数组 `<=16` 转 `Map`，涵盖 `call_ids`、`content`、`id`、`tool_name`、`http_status` 及 `\uXXXX` 转义等价键）；`parity2.mjs` 源码与解压包全部对齐（`control=0/GO`, `future=1/HOLD`, 其余 8 项=`2/ERR`, 0 回显），`stress.mjs` `shadowCitation=[null,null,null]`，`verify_parity.mjs` **290/290**，`moon test` **72/72**。
- **Stage B（`45effec`）— 跨语言叶序一致与 v2 零空层 120 条样本**：冻结旧 128+120 不改；`verify_openhands_leaf_order.mjs` 验证 JS/Python 12 合成叶值 0 偏差；生成 [`docs/openhands-negative-sample-v2-120.csv`](docs/openhands-negative-sample-v2-120.csv) 与 [`docs/openhands-negative-manifest-v2.json`](docs/openhands-negative-manifest-v2.json)（19 层全部非零，UTF-8 字节层覆盖率 `24.29%/17.37% -> 100%/100%`，精确有理数 `num/den`）；`verify_openhands_review.mjs` **24/24**（含纯合成 HT 置信区间测试；真实结果保持 `confirmed_n=0, formal_precision=null, formal_fn_rate=null, recall=null`）。
- **Stage C（`00041ea`）— API 边界、14 项压力等价、统一终点基准与规模曲线**：明确标注 `new_with_known_dups` 拟于 `v0.3.0` 弃用；仓外独立消费验证 `FULL/B1/B2 = GO,HOLD,ERR`（`js` & `wasm-gc`）；`verify_stress_equiv.mjs` **14/14**；修正 `bench_provenance.mjs` 统一终点 `after_JSON_parse` 并用未舍入比值判门槛（`B1`: `-10.66% / -43.75% RSS 4/4`；`B2`: `+4.17% / -49.85% RSS 4/4`）；新增 `1k/10k/50k` 资源曲线（50k 最高 `142 MiB`）。
- **Stage D — 零仓库 quickstart 与单一验收清单**：`trajectlint-cli-0.2.0.zip` 内置 `trajectlint_validate.mjs` 与 `examples/*.jsonl`（全部文本 LF 归一化保证双克隆字节一致）；新增自动生成 [`docs/acceptance-manifest.json`](docs/acceptance-manifest.json) 并清理 `README.md` 过时计数与过度声明。

### 原生发布门禁 API、统计不确定性修正、证据驱动清单与规模门禁 · 2026-12-30 · 响应 `review-c434dbf`（基线 `c434dbf`）

- **Stage A（`601f2fc`）— 纯 MoonBit 严格发布 API**：新增 `publish.mbt`、`ProvenanceStreamSession::new_publishable`、`B2TwoPassSession::new_publishable` 及桥接导出（`audit_publishable` / `stream_begin_publishable` / `b2_begin_publishable`），`cli.mjs`/`audit_unified.mjs`/`integration/demo_60s` 默认走严格发布门禁，原有低层 API 保持兼容；`verify_publishable_api.mjs` **13/13**、仓外独立消费者 **9 例 × FULL/B1/B2**（`js` & `wasm-gc`）全通过、`moon test` **73/73**。
- **Stage B（`d9f2a82`）— 非二元门禁与精确有限总体置信区间**：修复 `oneBinary`/`oneUnclear` 错误输出正式指标的缺陷（非二元存在时一律 `null`）；冻结 `v1`（含零入样层）禁止输出全总体估计；以 **Bonferroni 精确超几何 95% 同时区间**替代退化 `[0,0]` Wald 区间（v2 全净 `ci=[0, 0.411657]`，穷举小总体覆盖率 `1.0 >= 0.95`）；`verify_openhands_review.mjs` **31/31**，真实样本保持空白未审。
- **Stage C（`dd7ce8a`）— 证据驱动验收生成器与 Node 多版本矩阵**：删除签入的硬编码 `docs/acceptance-manifest.json`，改为 `docs/acceptance-plan.json` + 运行时 `_build/acceptance/acceptance-manifest.json`（空目录一律 `not_run`，失败/截断/过期 SHA 一律 `failed`；`verify_acceptance_generator.mjs` **6/6**）；CI 新增 `ubuntu-latest`/`windows-latest` × Node `20.19.5`/`22.22.2`/`24.22.2` 发行包验证矩阵。
- **Stage D — 18 点规模门禁、`multi6` 同负载曲线与文档收口**：`bench_scale_curve.mjs` 新增 `--out`/`--verify`/`--profile multi6` 与最后一块/`finish()` 后 RSS 采样（默认写入 `_build/bench/` 不污染工作树）；`verify_scale_curve_gate.mjs` **7/7** 故障注入测试通过；`README.md` 默认接入示例切换至严格发布 API。

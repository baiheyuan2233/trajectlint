# TrajectLint `0.3.0` · 正式发行说明与安装复验

[Mooncakes](https://mooncakes.io/docs/baiheyuan2233/trajectlint) · [注册表清单](https://mooncakes.io/api/v0/manifest/baiheyuan2233/trajectlint@0.3.0) · [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0) · [发布源码（`v0.3.0`）](https://github.com/baiheyuan2233/trajectlint/tree/63e13854dc0279b5c8d31ee495701d6e72f6f07e) · [`main` 发布 CI](https://github.com/baiheyuan2233/trajectlint/actions/runs/52931271387) · [历史 `0.2.0` 记录](release-0.2.0.md)

2026-12-31 正式发布，Apache-2.0，不覆盖已发布的 Mooncakes `0.2.0` 与历史记录。

## 1. 发行产物与校验值（SHA-256）

| 产物 | 来源 / 访问地址 | SHA-256 |
| :--- | :--- | :--- |
| Mooncakes 库包 `baiheyuan2233/trajectlint@0.3.0` | `moon publish`（提交 `63e13854dc0279b5c8d31ee495701d6e72f6f07e`，[注册表清单](https://mooncakes.io/api/v0/manifest/baiheyuan2233/trajectlint@0.3.0)） | `55c77f7bd89090560860812fe30f67bdf6be270490ad4ad8af69c1e7c371f48f` |
| 独立离线 CLI `trajectlint-cli-0.3.0.zip` | [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/download/v0.3.0/trajectlint-cli-0.3.0.zip)（Linux CI `canonical-cli-build`，Run `52931271387` / `52921332476` 字节一致，6 项 OS×Node 矩阵验证） | `9e074d9f6d63a9b78a1e977e4c6952692cf41a582917f0394a3ba6428d0ae83e` |
| CLI 文件清单 `trajectlint-cli-0.3.0.files.json` | [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/download/v0.3.0/trajectlint-cli-0.3.0.files.json)（12 文件逐一 SHA-256） | `a9f65ea5145237f73918c60894c399e8fbac15e48a9a817cc57f9013a156e413` |

> 上述两份 Release 附件已从公开下载链接重新下载并完成字节哈希与 `node scripts/verify_canonical_cli_artifact.mjs --expected-version 0.3.0` 全量复验（`file_count: 12`，`ok: true`）。`v0.3.0` 标签永久锁定于提交 `63e13854dc0279b5c8d31ee495701d6e72f6f07e`，发布后文档更新作为独立后续提交进入 `main`，不移动标签。

## 2. 核心更新

1. **纯 MoonBit 结构化字段绑定核验核心（`field_binding.mbt`）**
   - 新增独立可选入口 `verify_field_bindings`、`verify_field_bindings_strict`、`verify_field_bindings_json`（及可选 JS/WasmGC 桥导出），不改变 `0.2.0` 既有公开 API 与默认 `R08` 裁决语义。
   - 提供原始匿名输入坐标（`assertion_pos` / `citation_pos` / `assertion_positions` / `citation_positions`）、重复 `claim_id` 剥夺 `verified` 资格与顺序无关性、答错/晚到与主动暂缓严格分离，以及完整 signed `Int64` 范围（零浮点中转）。
   - 三方共享输入差分校验（JS === WasmGC 零宿主导入 === 独立 Python 参考实现）：**56/56** 一致 + **5/5** 阴性对照自检。
2. **因果诊断、最小复现、策略对照与离线工作台**
   - `causal_graph.mbt` / `causal_analysis.mbt` / `root_cause.mbt`：区分 `Explicit` / `Inferred` 边，按 `ProvableViolation` / `CandidateRootCause` / `InsufficientEvidence` 三类认识论输出零回显根因诊断。
   - `dependency_slice.mbt` / `minimizer.mbt`：反向依赖切片 + 确定性 `ddmin`。
   - `wait_replay.mbt`：**8 族（17 项）**等待与重试策略对照与 Pareto 前沿，严格区分 **1 族观察基线**（`immediate_answer`，`observed`）、**6 族反事实等待/暂缓策略**（`counterfactual_estimate`）与 **1 族需重跑验证的超时重试策略**（`timeout_then_retry`，`unverifiable_requires_rerun`）。
   - `scripts/build_lab.mjs`：五页离线 WasmGC 工作台（严格 `connect-src 'none'` CSP；从仓库或 Actions `trajectlint-offline-lab` 获取，不在 Mooncakes 库包内）。
3. **PocketFlow 演示适配层严格化（仓内维护者自建插桩示例）**
   - 严格 JSON 重复键（含 `\uXXXX` 转义等价键）、十进制精确解析（`parse_float=Decimal` + `parse_constant` 拒收 `NaN`/`Infinity` + 长度 `<= 64`、指数 `|exp| <= 30`）与嵌套字段类型校验。
   - **金额精度建议**：调用方传入精确金额时应优先使用十进制字符串（如 `"89.00"`）；若调用方已先经 IEEE-754 `float` 舍入，适配层无法恢复已丢失精度。
   - 39 项原始轨迹端到端用例 + 11 项精度与有界拒收回归 + 4 项定向阴性门禁自检全部纳入 CI。
4. **CI 单一版本来源与严格产物校验**
   - `.github/workflows/stable_check.yml` 仅从根 `moon.mod` 解析一次版本号并传递给全部 6 个矩阵作业（Ubuntu/Windows × Node `20.19.5` / `22.22.2` / `24.22.2`）；`scripts/verify_canonical_cli_artifact.mjs` 精确校验文件名、SHA-256、文件数、清单版本与冒烟运行。

## 3. 安装与独立验证记录

### MoonBit 核心库（Mooncakes）

```sh
moon update
moon add baiheyuan2233/trajectlint@0.3.0
```

在消费者 `moon.pkg` 导入 `"baiheyuan2233/trajectlint" @tl,`。发布后已在全新无 `moon.work`、无本地路径依赖的临时目录中直接从 Mooncakes 安装 `0.3.0`，实测通过：
- 字段绑定消费者（`integration/field_binding_consumer/main.mbt`，覆盖 `verify_field_bindings`、`verify_field_bindings_strict`、`verify_field_bindings_json`、`Int64` 极小值、篡改前缀、未知库存、`ALL_DEFERRED` 与空 sidecar 绕过拒收）：`moon check --deny-warn` 与 `moon run .` 在 `--target js` 和 `--target wasm-gc` 均输出 `FIELD_BINDING_CONSUMER_OK`。
- 历史 `0.2.0` 冒烟消费者（`examples/registry_smoke_consumer/main.mbt`）：在 `--target js` 和 `--target wasm-gc` 均输出 `REGISTRY_SMOKE_CONSUMER_OK GO,HOLD,ERR`。

### 独立离线 CLI（GitHub Release 附件）

从 [GitHub Release `v0.3.0`](https://github.com/baiheyuan2233/trajectlint/releases/tag/v0.3.0) 下载 `trajectlint-cli-0.3.0.zip` 与 `trajectlint-cli-0.3.0.files.json`，解压后在同一目录运行（推荐 Node 20.19.5 / 22.22.2 / 24.22.2）：

```sh
node cli.mjs --provenance-strict examples/future_evidence.jsonl
node cli.mjs --provenance-strict examples/future_evidence_fixed.jsonl
```

## 4. 诚实边界与未验证范围

- **`independent_third_party_adoption: 0`**：PocketFlow 接入、仓内消费者及仓外独立安装验收均为维护者自建验证，不虚构第三方采用。
- **能力边界**：结构化字段绑定核验与受控演示语法适配**不**证明大模型内部实际使用过证据，也**不是**通用自然语言事实核查。
- **未验证范围**：macOS 真 Chrome CDP（仅 Ubuntu/Windows）、其余未测 `Node 20.x` 小版本、超出 `Int64` 有效精度的科学计数法数值、自由自然语言回答。
- **相关文档**：[0.2.0 → 0.3.0 迁移指南](release-0.3.0-migration.md) · [0.3.0 发布核对清单](release-0.3.0-checklist.md) · [历史 0.2.0 发布记录](release-0.2.0.md)。

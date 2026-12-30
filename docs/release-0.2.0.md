# TrajectLint 0.2.0 · 安装与三个实验

[Mooncakes](https://mooncakes.io/docs/baiheyuan2233/trajectlint) · [注册表清单](https://mooncakes.io/api/v0/manifest/baiheyuan2233/trajectlint@0.2.0) · [发布源码](https://github.com/baiheyuan2233/trajectlint/tree/6cfddc6e603864f3dc6fd715275b1c2688181ec5) · [发布 CI](https://github.com/baiheyuan2233/trajectlint/actions/runs/52712910257)

2026-12-30 发布，Apache-2.0。注册表 ZIP 的 SHA-256 为 `e8c14fc071d93fa433580a5feb5621fb2d85765317c7c18fdea6bf31d63e277e`。三平台验收清单与发布包的 35 个文件摘要逐一匹配。每个平台 24 项通过，1 项已披露例外（边界集 R02、R03 技术文本误伤）。发布后追加的文档和测试未改变注册表制品。

## MoonBit 库

在已有 MoonBit 模块内运行 `moon update` 和 `moon add baiheyuan2233/trajectlint@0.2.0`，在消费包的 `moon.pkg` 导入列表中加入 `"baiheyuan2233/trajectlint" @tl,`。参考[消费代码](../examples/registry_smoke_consumer/main.mbt)。要从仓库根目录重跑独立安装验证，可执行以下命令。

```sh
node scripts/release_rehearsal.mjs --registry-smoke --version 0.2.0
```

发布后已在无 moon.work 的临时项目中，从注册表安装并在 JS、WasmGC 上复验 GO、HOLD、ERR。该实验由项目维护方完成，不能计入第三方采用。

## 命令行和离线网页

从[发布 CI 的 Artifacts](https://github.com/baiheyuan2233/trajectlint/actions/runs/52712910257#artifacts) 下载 `trajectlint-replay`，解压后在同一目录运行下列命令，推荐 Node 22 或 24。也可直接打开 TrajectLint.html。CLI 与 HTML 单独分发。样本为合成记录，输入需符合 TrajectLint 的字段约定。命令按独立调用展示，预期的非零退出码会中断开启了遇错即停的脚本。

### 1. 数据集发布前检查

```sh
node cli/cli.mjs --provenance-strict samples/01-late.jsonl
node cli/cli.mjs --provenance-strict samples/02-on-time.jsonl
```

第一条因 R08-FUTURE-EVIDENCE 返回 HOLD（退出 1），第二条 GO（退出 0）。格式或字段类型错误退出 2，错误对象写到 stderr。检查通过仍可能有警告。

### 2. 分享前脱敏

```sh
node cli/cli.mjs --provenance-strict samples/05-email.jsonl --redact clean.jsonl
node cli/cli.mjs --provenance-strict clean.jsonl
```

目标必须是新文件。首次命中邮箱，清理后重扫通过才写出。若同时有迟交引用，严格模式保留阻断。仅用 `--redact` 会跳过 R08。未知或拆分凭据仍可能漏检，分享前需人工复查。

### 3. 复盘交付顺序

```sh
node live.mjs
node verify.mjs
```

第一条生成两份现场计时的合成记录，阅读[实验设计](../scripts/replay/README.md)。缺少异步交付时间时严格模式记为不可核验；引用指向的调用若晚于回答交付，记为失败。同步调用发生重叠可能只触发 R01 警告。相邻同步调用显式声明相同非空 parallel_group 时可以重叠。

在包含新增脚本的仓库根目录执行 `node scripts/verify_workflows.mjs <解压目录>`，可对发布时的 CLI 重跑 12 组断言，包括重试目标、并行组、写盘和退出码。此脚本在发布后新增，独立于包内 verify.mjs。所有结果描述规则行为，不能推断真实检出率、事实准确性或合规性。

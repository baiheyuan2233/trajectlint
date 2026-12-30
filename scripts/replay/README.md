# TrajectLint 离线复验

双击 TrajectLint.html，在新版 Chrome 或 Edge 里点「与回答同时」，再点「晚 1 纳秒」。仅交付时间发生变化。若上游没有记录该精度，工具不能推断实际顺序。

## 等待模拟（仓库新增功能）

网页点击「等待模拟」比较六条合成轨迹，或在本地文件页导入自己的 TrajectLint JSONL。在解压目录用 Node 22 或 24 执行 `node wait.mjs samples/01-late.jsonl`。原始 HOLD 退出 1，即使模拟的最后一档为 GO。原始 GO 退出 0，输入或环境错误退出 2。回放最多 2 MiB、1000 条、每行 256 KiB。只做事后估算，不输出改写的轨迹，不应据此放行原文件。

在可写的解压目录执行 `node experiment.mjs` 可重跑 96 条合成订单的并发实验。它比较 0、100、500 毫秒三种策略，输出目录包含实测轨迹及汇总。按时等到的成本之外，模型还单列计时器超时成本。实测时间包含调度开销，结果可能与估计不同。合成样本不代表线上发生率。

## 运行一次本地实验

解压后在本目录运行以下命令。推荐 Node.js 22 或 24，无需联网、安装依赖或安装 MoonBit。

```sh
node live.mjs
node verify.mjs
```

第一条命令并发读取两份合成商品资料。两轮回答固定为“有货，售价 89 元”。第一轮暂缓交付价格，第二轮等交付后再回答。文件读取完成、调用交付回调与回答发出分别记录时间。实验用约 5 毫秒的等待控制顺序，以进程单调时钟实测间隔，锚定到一次 UTC 读数。纳秒是输出单位，实际分辨率因设备而异。

| 文件 | 交付减回答 | 基础审计 | 严格审计 |
|---|---|---|---|
| late.jsonl | 正值 | GO | HOLD，R08-FUTURE-EVIDENCE |
| on-time.jsonl | 负值 | GO | GO |

把终端末尾临时目录中的两个文件拖入网页「本地文件」复验。用户手动执行的实验会保留该目录。也可以直接用 samples 里的六个固定样本。这是自建调度实验，不能证明模型的推理过程，也不能估算真实事故率。

第二条命令核对本地文件摘要，检查 6 个固定样本、3 个跨时区边界、1 个重复键输入和 2 个重新生成的现场样本。比较 CLI 批量、流式和从网页提取的 WasmGC 模块。Node 20 只检查 CLI，显式跳过 WasmGC。摘要用于检查文件一致性，来源请对照 GitHub Actions 和 checksums.json 中的提交。GO 仅表示通过当前规则。

**English** — Open TrajectLint.html in a recent Chrome or Edge. Run `node live.mjs` for two timed synthetic trials and `node verify.mjs` for 12 offline comparisons. Use Node 22 or 24 for WasmGC. A passing trace does not establish factual correctness or anonymity.

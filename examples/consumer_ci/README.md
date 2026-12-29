# 自建 CI 消费工程示例（`examples/consumer_ci`）

> **声明**：本目录为项目**自建**最小 CI 消费示例，**不代表**任何外部独立维护者采用（当前外部采用 **`0`**）。

## 离线接入命令

```sh
# 1. 解压独立离线 CLI 包（与 Mooncakes 纯库包相互独立）
python3 -m zipfile -e _build/publish/trajectlint-cli-0.2.0.zip ./dist

# 2. 在任意目录（无论父级 package.json 为 commonjs / module / 无声明）运行门禁
node ./dist/cli.mjs --provenance-strict path/to/trajectories.jsonl

# 3. 退出码约定
#    0 = GO（发布放行）
#    1 = HOLD（阻断发布，stdout 始终为可解析 JSON 报告）
#    2 = 输入结构错误 / 参数冲突 / 缺桥 / 读盘失败（stderr JSON，无原文与路径回显）
```

## 运行四态自检

```sh
node examples/consumer_ci/run_ci_check.mjs
```

覆盖 4 类合成发布样本（干净 `GO` / 未来证据 `HOLD` / 隐私残留 `HOLD` / 结构错误退出 `2`），并在 CommonJS 父项目下实测离线解压包。

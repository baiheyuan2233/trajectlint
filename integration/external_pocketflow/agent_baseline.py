"""Offline dual-tool PocketFlow AsyncFlow baseline (NO TrajectLint instrumentation).

Uses verbatim upstream `pocketflow` (The-Pocket/PocketFlow, MIT) at pinned SHA
f74d023f93607b8c3268133339a5e532a949898c. Zero network calls, zero API keys.
"""

from __future__ import annotations

import asyncio
import os
import sys
from typing import Any, Dict

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "upstream"))

from pocketflow import AsyncFlow, AsyncNode  # noqa: E402


SYNTHETIC_CATALOG: Dict[str, Dict[str, str]] = {
    "stock": {
        "url": "https://catalog.local.invalid/stock/item-13",
        "content": (
            "Synthetic offline catalog inventory record for item 13. "
            "Available in warehouse A with twelve units currently ready to ship."
        ),
    },
    "price": {
        "url": "https://catalog.local.invalid/price/item-13",
        "content": (
            "Synthetic offline catalog price record for item 13. "
            "Current retail unit price is CNY 89, effective for the current month."
        ),
    },
}


async def run_local_tool(
    tool_key: str, compute_ms: int, delivery_ms: int
) -> Dict[str, Any]:
    await asyncio.sleep(compute_ms / 1000.0)
    await asyncio.sleep(delivery_ms / 1000.0)
    item = SYNTHETIC_CATALOG[tool_key]
    return {"tool_key": tool_key, "url": item["url"], "content": item["content"]}


class DispatchDualToolsNode(AsyncNode):
    async def prep_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        return shared

    async def exec_async(self, shared: Dict[str, Any]) -> Dict[str, asyncio.Task]:
        stock_task = asyncio.create_task(run_local_tool("stock", 50, 70))
        price_task = asyncio.create_task(run_local_tool("price", 150, 270))
        return {"stock": stock_task, "price": price_task}

    async def post_async(
        self, shared: Dict[str, Any], prep_res: Any, exec_res: Dict[str, asyncio.Task]
    ) -> str:
        shared["tasks"] = exec_res
        return "answer"


class AnswerDualToolNode(AsyncNode):
    async def prep_async(self, shared: Dict[str, Any]) -> Dict[str, asyncio.Task]:
        return shared["tasks"]

    async def exec_async(self, tasks: Dict[str, asyncio.Task]) -> Dict[str, Any]:
        # Baseline bug: answers immediately before async tool deliveries arrive.
        return {"answer": "Item 13 is in stock and priced at CNY 89.", "ready": []}

    async def post_async(
        self, shared: Dict[str, Any], prep_res: Any, exec_res: Dict[str, Any]
    ) -> str:
        shared["result"] = exec_res
        return "done"


async def main() -> None:
    shared: Dict[str, Any] = {"question": "Is item 13 in stock and what is the price?"}
    dispatch = DispatchDualToolsNode()
    answer = AnswerDualToolNode()
    dispatch - "answer" >> answer
    flow = AsyncFlow(start=dispatch)
    await flow.run_async(shared)
    await asyncio.gather(*shared["tasks"].values())
    print(shared["result"]["answer"])


if __name__ == "__main__":
    asyncio.run(main())

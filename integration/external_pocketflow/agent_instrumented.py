"""Offline dual-tool PocketFlow AsyncFlow instrumented with TrajectLintRecorder.

Supports real wait policy switching without modifying upstream PocketFlow:
- `missing_metadata`: omits `delivered_at` and `citations` (proves zero fabrication).
- `unfixed_no_wait`: answers immediately before either async tool delivers.
- `wait_first_280ms`: races pending deliveries with a 280ms timeout budget.
- `fixed_wait_500ms`: waits for both deliveries up to a 500ms timeout budget.
- `wait_all_required`: waits until all required async deliveries complete.
"""

from __future__ import annotations

import argparse
import asyncio
import os
import sys
from typing import Any, Dict, List

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "upstream"))
sys.path.insert(0, HERE)

from pocketflow import AsyncFlow, AsyncNode  # noqa: E402
from trajectlint_recorder import TrajectLintRecorder  # noqa: E402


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
    tool_key: str,
    call_id: str,
    compute_ms: int,
    delivery_ms: int,
    clock: Any,
) -> Dict[str, Any]:
    started_at = clock.now_iso()
    await asyncio.sleep(compute_ms / 1000.0)
    finished_at = clock.now_iso()
    await asyncio.sleep(delivery_ms / 1000.0)
    delivered_at = clock.now_iso()
    item = SYNTHETIC_CATALOG[tool_key]
    return {
        "call_id": call_id,
        "tool_key": tool_key,
        "tool_name": f"{tool_key}_lookup",
        "url": item["url"],
        "content": item["content"],
        "started_at": started_at,
        "finished_at": finished_at,
        "delivered_at": delivered_at,
    }


class DispatchDualToolsNode(AsyncNode):
    async def prep_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        return shared

    async def exec_async(self, shared: Dict[str, Any]) -> Dict[str, asyncio.Task]:
        clock = shared["recorder"].clock
        run_tag = shared["run_tag"]
        stock_task = asyncio.create_task(
            run_local_tool("stock", f"pf_stock_{run_tag}", 50, 70, clock)
        )
        price_task = asyncio.create_task(
            run_local_tool("price", f"pf_price_{run_tag}", 150, 270, clock)
        )
        await asyncio.sleep(0)  # allow both tasks to stamp started_at concurrently
        return {"stock": stock_task, "price": price_task}

    async def post_async(
        self, shared: Dict[str, Any], prep_res: Any, exec_res: Dict[str, asyncio.Task]
    ) -> str:
        shared["tasks"] = exec_res
        return "answer"


class AnswerDualToolNode(AsyncNode):
    async def prep_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        return shared

    async def exec_async(self, shared: Dict[str, Any]) -> Dict[str, Any]:
        policy = shared["policy"]
        tasks: List[asyncio.Task] = list(shared["tasks"].values())
        if policy in ("unfixed_no_wait", "missing_metadata"):
            pass
        elif policy == "wait_first_280ms":
            await asyncio.wait(
                tasks, timeout=0.280, return_when=asyncio.FIRST_COMPLETED
            )
        elif policy == "fixed_wait_500ms":
            await asyncio.wait(tasks, timeout=0.500, return_when=asyncio.ALL_COMPLETED)
        elif policy == "wait_all_required":
            await asyncio.gather(*tasks)
        else:
            raise ValueError(f"Unsupported policy: {policy}")

        answer_at = shared["recorder"].clock.now_iso()
        return {
            "answer": "Item 13 is in stock and priced at CNY 89.",
            "answer_at": answer_at,
        }

    async def post_async(
        self, shared: Dict[str, Any], prep_res: Any, exec_res: Dict[str, Any]
    ) -> str:
        shared["result"] = exec_res
        return "done"


async def execute_run(policy: str, run_tag: str) -> str:
    recorder = TrajectLintRecorder(trace_id=f"pocketflow_{policy}_{run_tag}")
    recorder.record_user_turn(1, "Is item 13 in stock and what is the price?")
    shared: Dict[str, Any] = {
        "policy": policy,
        "run_tag": run_tag,
        "recorder": recorder,
    }
    dispatch = DispatchDualToolsNode()
    answer = AnswerDualToolNode()
    dispatch - "answer" >> answer
    flow = AsyncFlow(start=dispatch)
    await flow.run_async(shared)

    results = await asyncio.gather(*shared["tasks"].values())
    omit_meta = policy == "missing_metadata"
    for r in results:
        recorder.record_tool_call(
            turn_index=2,
            call_id=r["call_id"],
            tool_name=r["tool_name"],
            url=r["url"],
            status="success",
            started_at=r["started_at"],
            finished_at=r["finished_at"],
            execution_mode="async",
            # Anti-fabrication: omit delivered_at when policy simulates missing metadata
            delivered_at=None if omit_meta else r["delivered_at"],
            http_status=200,
            content=r["content"],
        )

    citations = (
        None
        if omit_meta
        else [
            {
                "claim_id": "in_stock",
                "call_ids": [f"pf_stock_{run_tag}"],
                "role": "supporting",
            },
            {
                "claim_id": "sale_price",
                "call_ids": [f"pf_price_{run_tag}"],
                "role": "supporting",
            },
        ]
    )
    recorder.record_assistant_answer(
        turn_index=2,
        content=shared["result"]["answer"],
        answer_at=shared["result"]["answer_at"],
        citations=citations,
    )
    return recorder.to_jsonl()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--policy",
        required=True,
        choices=[
            "missing_metadata",
            "unfixed_no_wait",
            "wait_first_280ms",
            "fixed_wait_500ms",
            "wait_all_required",
        ],
    )
    parser.add_argument("--run-tag", default="r1")
    args = parser.parse_args()
    output = asyncio.run(execute_run(args.policy, args.run_tag))
    sys.stdout.write(output)


if __name__ == "__main__":
    main()

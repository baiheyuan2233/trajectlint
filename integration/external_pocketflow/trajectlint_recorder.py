"""Minimal offline TrajectLint JSONL recorder for Python async agents.

Anti-fabrication guarantees:
- Uses monotonic `time.perf_counter_ns()` anchored once to UTC wall clock.
- Never fabricates or backfills `delivered_at`, `started_at`, `finished_at`, or
  `citations` when omitted by the caller.
- Emits valid UTF-8 JSONL compatible with TrajectLint strict publishable audit.
"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
import json
import time
from typing import Any, Dict, List, Optional


class MonotonicUtcClock:
    """Monotonic clock anchored to UTC epoch without floating-point drift."""

    def __init__(self) -> None:
        self._wall_origin = datetime.now(timezone.utc)
        self._mono_origin_ns = time.perf_counter_ns()

    def now_iso(self) -> str:
        delta_ns = max(0, time.perf_counter_ns() - self._mono_origin_ns)
        delta_us = delta_ns // 1000
        ts = self._wall_origin + timedelta(microseconds=delta_us)
        return ts.strftime("%Y-%m-%dT%H:%M:%S.") + f"{ts.microsecond:06d}Z"


class TrajectLintRecorder:
    """Records agent turns, async tool deliveries, and explicit claim citations."""

    def __init__(self, trace_id: str, overall_status: str = "success") -> None:
        self.trace_id = trace_id
        self.overall_status = overall_status
        self.clock = MonotonicUtcClock()
        self.turns: List[Dict[str, Any]] = []
        self._pending_calls: Dict[int, List[Dict[str, Any]]] = {}
        self._referenced_call_ids: List[str] = []

    def record_user_turn(
        self, turn_index: int, content: str, timestamp: Optional[str] = None
    ) -> None:
        self.turns.append(
            {
                "turn_index": turn_index,
                "role": "user",
                "timestamp": timestamp if timestamp is not None else self.clock.now_iso(),
                "content": content,
            }
        )

    def record_tool_call(
        self,
        turn_index: int,
        call_id: str,
        tool_name: str,
        url: str,
        status: str,
        started_at: Optional[str],
        finished_at: Optional[str],
        execution_mode: str = "async",
        delivered_at: Optional[str] = None,
        http_status: int = 200,
        content: str = "",
        retry_of: Optional[str] = None,
    ) -> None:
        call: Dict[str, Any] = {
            "call_id": call_id,
            "tool_name": tool_name,
            "url": url,
            "status": status,
            "execution_mode": execution_mode,
            "http_status": http_status,
            "content": content,
        }
        # Anti-fabrication: omit timestamp fields completely when not observed.
        if started_at is not None:
            call["started_at"] = started_at
        if finished_at is not None:
            call["finished_at"] = finished_at
        if delivered_at is not None:
            call["delivered_at"] = delivered_at
        if retry_of is not None:
            call["retry_of"] = retry_of
        self._pending_calls.setdefault(turn_index, []).append(call)
        if call_id:
            self._referenced_call_ids.append(call_id)

    def record_assistant_answer(
        self,
        turn_index: int,
        content: str,
        answer_at: Optional[str] = None,
        citations: Optional[List[Dict[str, Any]]] = None,
    ) -> None:
        turn: Dict[str, Any] = {
            "turn_index": turn_index,
            "role": "assistant",
            "timestamp": answer_at if answer_at is not None else self.clock.now_iso(),
            "content": content,
        }
        # Anti-fabrication: never synthesize citations when caller omits them.
        if citations is not None:
            turn["citations"] = citations
        calls = self._pending_calls.pop(turn_index, [])
        if calls:
            turn["tool_calls"] = calls
        self.turns.append(turn)

    def to_record(self) -> Dict[str, Any]:
        # Attach any orphan pending calls to matching turns without inventing answers.
        for turn in self.turns:
            idx = turn["turn_index"]
            extra = self._pending_calls.pop(idx, None)
            if extra:
                turn.setdefault("tool_calls", []).extend(extra)
        return {
            "id": self.trace_id,
            "overall_status": self.overall_status,
            "unresolved_items": [],
            "referenced_call_ids": list(self._referenced_call_ids),
            "turns": self.turns,
        }

    def to_jsonl(self) -> str:
        return json.dumps(self.to_record(), ensure_ascii=False) + "\n"

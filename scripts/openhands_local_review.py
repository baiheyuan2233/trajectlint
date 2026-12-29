"""Local-only read-only helper for OpenHands stratified review sheet.

Default mode prints ONLY non-sensitive leaf indices, categories, and aggregate counts.
Minimal escaped context is displayed strictly in terminal ONLY when the maintainer
explicitly passes `--interactive --leaf <N> --cache-file <path>` (outside repo).
Never writes raw text into git, logs, or network requests.
"""

from __future__ import annotations

import argparse
import csv
import html
import json
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--sheet", default="docs/openhands-review-sheet-61.csv")
    parser.add_argument("--interactive", action="store_true")
    parser.add_argument("--leaf", type=int, default=0)
    parser.add_argument("--cache-file", default="")
    args = parser.parse_args()

    with Path(args.sheet).open("r", encoding="utf-8") as fh:
        rows = list(csv.DictReader(fh))

    if not args.interactive:
        by_cat: dict[str, int] = {}
        for r in rows:
            k = f"{r['field']}:{r['category']}"
            by_cat[k] = by_cat.get(k, 0) + 1
        print(json.dumps({"total_items": len(rows), "strata": by_cat, "note": "aggregate-only; pass --interactive --leaf <N> --cache-file <local_cache> to inspect locally"}, indent=2))
        return 0

    if not args.leaf or not args.cache_file:
        raise RuntimeError("--interactive requires both --leaf <N> and --cache-file <external_file>")

    data = json.loads(Path(args.cache_file).read_text(encoding="utf-8"))
    target = args.leaf
    idx = 0
    found = None

    def walk(x, field):
        nonlocal idx, found
        if found is not None:
            return
        if isinstance(x, str) and x:
            idx += 1
            if idx == target:
                found = (field, html.escape(x[:240]))
        elif isinstance(x, dict):
            for v in x.values():
                walk(v, field)
        elif isinstance(x, list):
            for v in x:
                walk(v, field)

    for row in data:
        for ev in row.get("trajectory", []):
            for fk in ("content", "message", "extras"):
                walk(ev.get(fk), fk)
            if found is not None:
                break
        if found is not None:
            break

    if found is None:
        raise RuntimeError(f"leaf {target} not found")
    print(f"[UNTRUSTED ESCAPED PREVIEW] leaf={target} field={found[0]} preview={found[1]!r}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

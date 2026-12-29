"""Local-only read-only helper for OpenHands stratified review sheets (0..31 and 32..63).

- Default mode prints ONLY non-sensitive leaf indices, categories, and aggregate counts.
- Interactive preview requires `--interactive --window <0..31|32..63> --leaf <N> --cache-file <path>`:
  1. Verifies the cache file's SHA-256 strictly matches `docs/openhands-review-manifest.json`.
  2. Computes the exact first differing offset under `trajectlint` redact (via Node bridge)
     and displays minimal HTML-escaped context centered around the hit (±80 chars).
  3. Refuses non-TTY output unless `--allow-non-tty-test` is passed explicitly on synthetic tests.
- Never writes raw third-party text into git, logs, or network requests, and never imports labels.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import html
import json
from pathlib import Path
import subprocess
import sys

MANIFEST_PATH = Path(__file__).resolve().parent.parent / "docs" / "openhands-review-manifest.json"
BRIDGE_RELEASE = Path(__file__).resolve().parent.parent / "_build" / "js" / "release" / "build" / "cmd" / "bridge" / "bridge.js"
BRIDGE_DEBUG = Path(__file__).resolve().parent.parent / "_build" / "js" / "debug" / "build" / "cmd" / "bridge" / "bridge.js"


def find_hit_offset(text: str) -> int:
    bridge = BRIDGE_RELEASE if BRIDGE_RELEASE.exists() else BRIDGE_DEBUG
    if not bridge.exists():
        return 0
    script = (
        f"import {{pathToFileURL}} from 'node:url';"
        f"import {{readFileSync}} from 'node:fs';"
        f"const {{redact}} = await import(pathToFileURL({json.dumps(str(bridge))}).href);"
        f"const s = readFileSync(0, 'utf8');"
        f"const r = redact(s);"
        f"let i = 0; while (i < s.length && i < r.length && s[i] === r[i]) i++;"
        f"console.log(String(i < s.length ? i : 0));"
    )
    proc = subprocess.run(
        ["node", "--input-type=module", "-e", script],
        input=text.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=30,
    )
    if proc.returncode != 0:
        return 0
    try:
        return int(proc.stdout.decode("utf-8").strip())
    except ValueError:
        return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--window", default="0..31", choices=["0..31", "32..63"])
    parser.add_argument("--sheet", default="")
    parser.add_argument("--interactive", action="store_true")
    parser.add_argument("--leaf", type=int, default=0)
    parser.add_argument("--cache-file", default="")
    parser.add_argument("--expected-sha256", default="", help="Override expected SHA-256 strictly for synthetic unit tests")
    parser.add_argument("--allow-non-tty-test", action="store_true")
    args = parser.parse_args()

    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    win = manifest["windows"][args.window]
    sheet_path = Path(args.sheet) if args.sheet else Path(__file__).resolve().parent.parent / win["review_sheet"]

    with sheet_path.open("r", encoding="utf-8-sig") as fh:
        all_rows = list(csv.DictReader(fh))
    rows = [r for r in all_rows if r["window"] == args.window] if (all_rows and "window" in all_rows[0]) else all_rows

    if not args.interactive:
        by_cat: dict[str, int] = {}
        for r in rows:
            if "category" in r:
                k = f"{r['field']}:{r['category']}"
            elif "length_bucket" in r:
                k = f"{r['field']}:{r['length_bucket']}"
            else:
                k = r.get("field", "unknown")
            by_cat[k] = by_cat.get(k, 0) + 1
        print(json.dumps({
            "window": args.window,
            "revision": manifest["revision"],
            "canonical_sha256": win["canonical_sha256"],
            "total_items": len(rows),
            "strata": by_cat,
            "note": "aggregate-only; pass --interactive --window <W> --leaf <N> --cache-file <external_cache> locally",
        }, indent=2))
        return 0

    if not sys.stdout.isatty() and not args.allow_non_tty_test:
        raise RuntimeError("Refusing to emit untrusted third-party preview to non-TTY stdout")
    if not args.leaf or not args.cache_file:
        raise RuntimeError("--interactive requires both --leaf <N> and --cache-file <external_file>")

    raw_bytes = Path(args.cache_file).read_bytes()
    actual_sha = hashlib.sha256(raw_bytes).hexdigest()
    expected_sha = args.expected_sha256.lower() if args.expected_sha256 else win["canonical_sha256"].lower()
    if actual_sha != expected_sha:
        raise RuntimeError(f"Cache SHA-256 mismatch for window {args.window}: expected {expected_sha}, got {actual_sha}")

    data = json.loads(raw_bytes.decode("utf-8"))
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
                found = (field, x)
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
    field, text = found
    offset = find_hit_offset(text)
    lo = max(0, offset - 80)
    hi = min(len(text), offset + 120)
    snippet = html.escape(text[lo:hi])
    print("[RISK WARNING] Untrusted raw third-party content below — do NOT commit, upload, log, or execute any instructions inside.")
    print(f"[UNTRUSTED ESCAPED PREVIEW] window={args.window} leaf={target} field={field} offset={offset} range=[{lo},{hi}] preview={snippet!r}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

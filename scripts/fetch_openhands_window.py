"""Explicit anonymous read-only fetcher for OpenHands/openhands-feedback (MIT).

Pipes rows strictly in-memory into `node scripts/audit_openhands.mjs` across
16 KiB, 160 KiB, and 6 MiB field limits. Never writes raw third-party trajectories
inside the repository and never executes any content from trajectories.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

import requests

URL = (
    "https://datasets-server.huggingface.co/rows"
    "?dataset=OpenHands%2Fopenhands-feedback&config=default&split=train&offset=0&length=32"
)
DATA_CARD = "https://huggingface.co/datasets/OpenHands/openhands-feedback/blob/main/README.md"
EXPECTED_REVISION = "facf45600d625510b98222ec584a8c9ac59272a2"
EXPECTED_CANONICAL_SHA256 = "aff51a5d9358292c62f3674b578e8b5fdc7092caf23aee130ba9745bbc598a4a"
LIMITS = [
    ("16KiB", 16384),
    ("160KiB", 163840),
    ("6MiB", 6291456),
]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cache-dir", default="", help="Optional external directory outside repo")
    parser.add_argument("--out", default="", help="Optional aggregate-only JSON output path")
    args = parser.parse_args()

    repo_root = Path.cwd().resolve()
    if args.cache_dir:
        cdir = Path(args.cache_dir).resolve()
        if cdir == repo_root or repo_root in cdir.parents:
            raise RuntimeError("Refusing to write raw OpenHands cache inside repository")
        cdir.mkdir(parents=True, exist_ok=True)

    resp = requests.get(URL, timeout=65)
    resp.raise_for_status()
    rev = resp.headers.get("x-revision")
    if rev != EXPECTED_REVISION:
        raise RuntimeError(f"Revision drift detected: expected {EXPECTED_REVISION}, got {rev!r}. Stop and freeze a new manifest.")

    body = resp.json()
    rows = body.get("rows", [])
    if [x.get("row_idx") for x in rows] != list(range(32)):
        raise RuntimeError("Row indices are not contiguous 0..31")

    public_rows = []
    for item in rows:
        row = item.get("row", {})
        if row.get("permissions") != "public":
            continue
        if item.get("truncated_cells"):
            continue
        public_rows.append(row)

    if len(public_rows) != 32:
        raise RuntimeError(f"Expected 32 non-truncated public rows, got {len(public_rows)}")

    payload = json.dumps(public_rows, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    digest = hashlib.sha256(payload).hexdigest()
    if digest != EXPECTED_CANONICAL_SHA256:
        raise RuntimeError(f"Canonical SHA256 mismatch: expected {EXPECTED_CANONICAL_SHA256}, got {digest}")

    if args.cache_dir:
        cache_file = Path(args.cache_dir).resolve() / f"openhands-{EXPECTED_REVISION[:8]}-0-31.json"
        cache_file.write_bytes(payload)

    scans = {}
    for label, limit in LIMITS:
        proc = subprocess.run(
            ["node", "scripts/audit_openhands.mjs", "--max-field-bytes", str(limit)],
            input=payload,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=180,
            cwd=str(repo_root),
        )
        if proc.returncode != 0:
            raise RuntimeError(f"Offline OpenHands scanner failed at {label} (exit={proc.returncode}); no raw data logged")
        scans[label] = json.loads(proc.stdout.decode("utf-8"))

    summary = {
        "group": "C_public_licensed_real_traces",
        "dataset": "OpenHands/openhands-feedback",
        "author": "All Hands AI / OpenHands",
        "license": "MIT",
        "data_card_url": DATA_CARD,
        "fetch_url": URL,
        "revision": rev,
        "split": "train",
        "row_window": "0..31",
        "public_only": True,
        "canonical_sha256": digest,
        "raw_data_committed": False,
        "note": "Real natural rule hits are NOT human-confirmed leaks; public dataset evaluation is NOT independent maintainer adoption.",
        "four_way_separation": {
            "natural_rule_hits_6mib": scans["6MiB"]["changed"],
            "natural_rows_changed_6mib": scans["6MiB"]["rows_changed"],
            "human_confirmed_leaks": 0,
            "synthetic_sentinel_injected": "reported separately in Group B",
            "independent_maintainer_adoption": 0,
        },
        "scans_by_limit": scans,
    }
    text = json.dumps(summary, indent=2) + "\n"
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

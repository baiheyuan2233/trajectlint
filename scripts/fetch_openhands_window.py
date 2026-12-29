"""Explicit anonymous read-only fetcher for OpenHands/openhands-feedback (MIT).

Supports configurable `--offset` and `--length` windows (default 0..32).
Records Python fetcher peak RSS and Node scanner peak RSS SEPARATELY.
Never writes raw third-party trajectories inside the repository and never executes content.
Outputs `human_review` with `reviewed_n: 0` and `null` TP/FP/precision (never hardcoded 0).
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

import requests

DATA_CARD = "https://huggingface.co/datasets/OpenHands/openhands-feedback/blob/main/README.md"
EXPECTED_REVISION = "facf45600d625510b98222ec584a8c9ac59272a2"
KNOWN_WINDOW_SHA256 = {
    (0, 32): "aff51a5d9358292c62f3674b578e8b5fdc7092caf23aee130ba9745bbc598a4a",
    (32, 32): "0e8b7e2a8bd29e9c4f4134a7a31052a0f0d85ba7a310c3ab0179cfe5a3aad5d6",
}
LIMITS = [
    ("16KiB", 16384),
    ("160KiB", 163840),
    ("6MiB", 6291456),
]


def get_python_max_rss_kib() -> int | None:
    if sys.platform != "win32":
        import resource
        r = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        return int(r if sys.platform != "darwin" else r // 1024)
    try:
        import ctypes
        from ctypes import wintypes

        class PROCESS_MEMORY_COUNTERS(ctypes.Structure):
            _fields_ = [
                ("cb", wintypes.DWORD),
                ("PageFaultCount", wintypes.DWORD),
                ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t),
                ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t),
            ]

        pmc = PROCESS_MEMORY_COUNTERS()
        pmc.cb = ctypes.sizeof(PROCESS_MEMORY_COUNTERS)
        GetCurrentProcess = ctypes.windll.kernel32.GetCurrentProcess
        GetCurrentProcess.restype = wintypes.HANDLE
        GetProcessMemoryInfo = ctypes.windll.psapi.GetProcessMemoryInfo
        GetProcessMemoryInfo.argtypes = [
            wintypes.HANDLE,
            ctypes.POINTER(PROCESS_MEMORY_COUNTERS),
            wintypes.DWORD,
        ]
        GetProcessMemoryInfo.restype = wintypes.BOOL
        if GetProcessMemoryInfo(GetCurrentProcess(), ctypes.byref(pmc), pmc.cb):
            val = int(pmc.PeakWorkingSetSize // 1024)
            return val if val > 0 else None
    except Exception:
        return None
    return None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--offset", type=int, default=0)
    parser.add_argument("--length", type=int, default=32)
    parser.add_argument("--cache-dir", default="", help="Optional external directory outside repo")
    parser.add_argument("--out", default="", help="Optional aggregate-only JSON output path")
    parser.add_argument("--classify-out", default="", help="Optional zero-raw-data stratified labels JSON path")
    args = parser.parse_args()

    repo_root = Path.cwd().resolve()
    if args.cache_dir:
        cdir = Path(args.cache_dir).resolve()
        if cdir == repo_root or repo_root in cdir.parents:
            raise RuntimeError("Refusing to write raw OpenHands cache inside repository")
        cdir.mkdir(parents=True, exist_ok=True)

    url = (
        "https://datasets-server.huggingface.co/rows"
        f"?dataset=OpenHands%2Fopenhands-feedback&config=default&split=train&offset={args.offset}&length={args.length}"
    )
    resp = requests.get(url, timeout=65)
    resp.raise_for_status()
    rev = resp.headers.get("x-revision")
    if rev != EXPECTED_REVISION:
        raise RuntimeError(
            f"Revision drift detected: expected {EXPECTED_REVISION}, got {rev!r}. Stop and freeze a new manifest."
        )

    body = resp.json()
    rows = body.get("rows", [])
    expected_idxs = list(range(args.offset, args.offset + args.length))
    if [x.get("row_idx") for x in rows] != expected_idxs:
        raise RuntimeError("Row indices are not contiguous for requested window")

    public_rows = []
    non_public_excluded = 0
    truncated_excluded = 0
    for item in rows:
        row = item.get("row", {})
        if row.get("permissions") != "public":
            non_public_excluded += 1
            continue
        if item.get("truncated_cells"):
            truncated_excluded += 1
            continue
        public_rows.append(row)

    payload = json.dumps(public_rows, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    digest = hashlib.sha256(payload).hexdigest()
    expected_sha = KNOWN_WINDOW_SHA256.get((args.offset, args.length))
    if expected_sha is not None and digest != expected_sha:
        raise RuntimeError(f"Canonical SHA256 mismatch for {(args.offset, args.length)}: expected {expected_sha}, got {digest}")

    if args.cache_dir:
        cache_file = Path(args.cache_dir).resolve() / f"openhands-{EXPECTED_REVISION[:8]}-{args.offset}-{args.offset + args.length - 1}.json"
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

    if args.classify_out and public_rows:
        cp = subprocess.run(
            ["node", "scripts/classify_openhands.mjs"],
            input=payload,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=180,
            cwd=str(repo_root),
        )
        if cp.returncode != 0:
            raise RuntimeError("classify_openhands.mjs failed; no raw data logged")
        cobj = {"revision": rev, "digest": digest, "window": f"{args.offset}..{args.offset + args.length - 1}", **json.loads(cp.stdout.decode("utf-8"))}
        Path(args.classify_out).write_text(json.dumps(cobj, indent=2) + "\n", encoding="utf-8")

    summary = {
        "group": "C_public_licensed_real_traces",
        "dataset": "OpenHands/openhands-feedback",
        "author": "All Hands AI / OpenHands",
        "license": "MIT",
        "data_card_url": DATA_CARD,
        "fetch_url": url,
        "revision": rev,
        "split": "train",
        "row_window": f"{args.offset}..{args.offset + args.length - 1}",
        "requested_rows": args.length,
        "public_rows_included": len(public_rows),
        "non_public_excluded": non_public_excluded,
        "truncated_excluded": truncated_excluded,
        "public_only": True,
        "canonical_sha256": digest,
        "raw_data_committed": False,
        "python_fetcher_maxRSS_KiB": get_python_max_rss_kib(),
        "rss_note": "Python fetcher maxRSS and each Node scanner maxRSS are reported separately; never conflate Node-only RSS with full pipeline peak.",
        "note": "Real natural rule hits are NOT human-confirmed leaks; public dataset evaluation is NOT independent maintainer adoption.",
        "human_review": {
            "reviewed_n": 0,
            "tp": None,
            "fp": None,
            "mixed": None,
            "unclear": None,
            "out_of_scope": None,
            "precision": None,
            "status": "not_reviewed",
        },
        "four_way_separation": {
            "natural_changed_items_6mib": scans["6MiB"]["changed"],
            "natural_leaf_strings_changed_6mib": scans["6MiB"]["leaf_strings_changed"],
            "natural_kv_secret_hits_6mib": scans["6MiB"]["kv_secret_hits"],
            "natural_key_name_hits_6mib": scans["6MiB"]["key_name_hits"],
            "natural_rows_changed_6mib": scans["6MiB"]["rows_changed"],
            "human_reviewed_n": 0,
            "human_precision": None,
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

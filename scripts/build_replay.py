"""Build and verify a portable replay directory from fresh release builds."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, encoding="utf-8").strip()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def stage(out):
    sha = run("git", "rev-parse", "HEAD")
    rev = sha[:10] + ("+dirty" if run("git", "status", "--porcelain") else "")
    version = re.search(r'version\s*=\s*"([^"]+)"', (ROOT / "moon.mod").read_text("utf8"))[1]
    archive = BUILD / "publish" / f"trajectlint-cli-{version}.zip"
    info = json.loads(archive.with_suffix(".files.json").read_bytes())
    require(info["build_source"]["git_sha"] == sha, "Rebuild CLI for current HEAD")
    require(digest(archive.read_bytes()) == info["zip_sha256"], "CLI archive mismatch")
    files = {row["path"]: row["sha256"] for row in info["files"]}
    with zipfile.ZipFile(archive) as z:
        require(sorted(z.namelist()) == sorted(files), "CLI inventory mismatch")
        for name, expected in files.items():
            data = z.read(name)
            dest = (out / "cli" / name).resolve()
            require(dest.is_relative_to(out / "cli") and digest(data) == expected, name)
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
    for name in ("TrajectLint.html", "LICENSE"):
        shutil.copyfile(BUILD / "lab" / name, out / name)
    require(rev in (out / "TrajectLint.html").read_text("utf8"), "Rebuild HTML for current HEAD")
    for name in ("live.mjs", "experiment.mjs", "wait.mjs", "verify.mjs", "README.md"):
        shutil.copyfile(ROOT / "scripts/replay" / name, out / name)
    shutil.copyfile(ROOT / "scripts/lab/engine.mjs", out / "engine.mjs")
    # Use the same sample factory as the browser. The verifier supplies independent expectations.
    samples = out / "samples"
    samples.mkdir()
    run("node", "--input-type=module", "-e", """
import {example} from './scripts/lab/engine.mjs'
import {writeFileSync} from 'node:fs'
import {join} from 'node:path'
for (const [name, ...args] of [
  ['01-late',8000],['02-on-time',5000],['03-equal',6000],
  ['04-one-nanosecond-late',6000,'timing',true],['05-email',5000,'email'],['06-missing',5000,'missing']
]) writeFileSync(join(process.argv[1],name+'.jsonl'),example(...args)+'\\n')
""", str(samples))
    hashes = {p.relative_to(out).as_posix(): digest(p.read_bytes())
              for p in sorted(out.rglob("*")) if p.is_file()}
    meta = {"revision": rev, "git_sha": sha, "cli_zip_sha256": info["zip_sha256"], "files": hashes}
    (out / "checksums.json").write_bytes((json.dumps(meta, indent=2) + "\n").encode())


def main():
    dest = BUILD / "replay"
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="replay ") as tmp:
        out = Path(tmp).resolve() / "next"
        out.mkdir()
        stage(out)
        subprocess.run(["node", str(out / "verify.mjs")], cwd=ROOT, check=True)
        prev = out.parent / "previous"
        if dest.exists():
            os.replace(dest, prev)
        try:
            os.replace(out, dest)
        except OSError:
            if prev.exists():
                os.replace(prev, dest)
            raise
    print(dest)


if __name__ == "__main__":
    main()

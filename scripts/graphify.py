"""Build a local AST index of committed CRM sources, or query the current revision."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

import milestone

CLI = ["uvx", "--from", "graphifyy==0.9.131", "graphify"]


def sources(directory, revision):
    # Extract regular source files only. Never follow links or include working changes.
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["git", "archive", revision, "lib", "test"],
                       stdout=archive, check=True)
        archive.seek(0)
        with tarfile.open(fileobj=archive) as files:
            for entry in files:
                path = Path(entry.name)
                if not entry.isfile() or path.is_absolute() or ".." in path.parts:
                    continue
                if path.suffix not in (".ex", ".exs"):
                    continue
                dest = directory / path
                dest.parent.mkdir(parents=True, exist_ok=True)
                with files.extractfile(entry) as src, dest.open("wb") as out:
                    shutil.copyfileobj(src, out)


def build(cache, revision):
    start = time.monotonic()
    target = cache / (revision + ".json")
    if not target.exists():
        cache.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            directory = Path(tmp)
            sources(directory, revision)
            ignore = Path(__file__).resolve().parents[1] / ".graphifyignore"
            shutil.copyfile(ignore, directory / ignore.name)
            subprocess.run([*CLI, "update", "."], cwd=directory, check=True, timeout=300,
                           stdout=sys.stderr)
            graph = directory / "graphify-out" / "graph.json"
            if not json.loads(graph.read_text()).get("nodes"):
                raise ValueError("empty graph")
            try:
                os.link(graph, target)
            except FileExistsError:
                pass
    return dict(graphifyRevision=revision, graphifyBuildMs=round((time.monotonic()-start)*1000))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["build", "query"])
    parser.add_argument("symbol", nargs="?")
    args = parser.parse_args()
    root = Path(milestone.git("rev-parse", "--show-toplevel"))
    cache = root / ".plans" / "graphify" / "0.9.131"
    revision = milestone.git("rev-parse", "HEAD")
    if args.action == "build":
        print(json.dumps(build(cache, revision)))
        return
    graph = cache / (revision + ".json")
    if not graph.is_file() or not args.symbol or args.symbol.startswith("-"):
        raise ValueError("need a prepared graph for HEAD and a symbol")
    subprocess.run([*CLI, "query", args.symbol, "--graph", str(graph), "--budget", "700"],
                   check=True, timeout=30, cwd=root)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError):
        sys.exit("Graph unavailable for HEAD. Use normal source search and record the fallback.")

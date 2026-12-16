"""Local dispatch utilities. No Linear credentials or authority to release a build."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
from datetime import datetime

import factory
from contract_gate import filled, require

CLASSES = {"blocker", "prerequisite", "follow-up", "release-risk"}


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def checkout(code, expected):
    require(re.fullmatch("[0-9a-f]{40}", expected), "expected a full SHA")
    require(not git("rev-parse", "--show-prefix"), "use the checkout root")
    branch = git("branch", "--show-current")
    if code:
        require(re.fullmatch("[A-Z]+[0-9]+", code) and branch == "milestone/" + code.lower(),
                "wrong milestone branch")
    else:
        require(branch and branch != "main" and not branch.startswith("milestone/"),
                "worker needs a dedicated branch")
    require(git("rev-parse", "HEAD") == expected, "wrong revision")
    require(not git("status", "--porcelain"), "dirty checkout")


def environment(root, run):
    require(re.fullmatch(r"[A-Za-z0-9_-]+", run), "invalid run")
    require("MIX_BUILD_PATH" not in os.environ and "MIX_BUILD_ROOT" not in os.environ
            and not (root / "_build").is_symlink(), "worker needs a private default build directory")
    partition = hashlib.sha256(f"{root}:{run}".encode()).hexdigest()[:16]
    deps = root / "deps"
    # T3 can supply Git worktrees under deps. Mix must never update them.
    if deps.is_symlink() or any(p.is_file() for p in deps.glob("*/.git")):
        deps = root / "_build" / "dispatch_deps"
    require(deps.resolve() == root.resolve() / deps.relative_to(root)
            and not any(p.is_symlink() for p in deps.glob("*"))
            and not any(p.is_file() for p in deps.glob("*/.git")), "refuse shared dependencies")
    return {"MIX_TEST_PARTITION": "dispatch" + partition, "MIX_DEPS_PATH": str(deps)}


def prepare(args):
    factory.load()
    checkout(args.code, args.sha)
    if args.code:
        require(re.fullmatch("[0-9a-f]{40}", args.base) and
                git("merge-base", args.base, args.sha) == args.base, "unrelated milestone base")
    settings = environment(Path.cwd(), args.run)
    env = {**os.environ, **settings}
    commands = [["pg_isready", "-h", "localhost", "-p", "5432"],
                ["mise", "exec", "--", "mix", "deps.get", "--check-locked"],
                ["mise", "exec", "--", "mix", "hex.audit"]]
    for command in commands:
        subprocess.run(command, env=env, stdout=sys.stderr, check=True)
    checkout(args.code, args.sha)
    require(Path("deps/ehos_contract_auth/packages/ehos_contract_auth/docs/without-ehos.md").is_file(),
            "missing verifier docs in deps, check T3 dependency checkout before dispatch")
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    return {"sha": args.sha, "env": settings, "suggestedPort": port}


def status(data):
    """Suggest a disjoint batch. Only factory authorize can release a builder."""
    approved, outside = data["approved"], data["discoveries"]
    rows = {row["id"]: row for row in data["issues"]}
    require(isinstance(approved, list) and approved and len(rows) == len(data["issues"])
            and len(set(approved)) == len(approved)
            and all(re.fullmatch(r"GRO-[1-9][0-9]*", key) for key in rows), "invalid issue IDs")
    require(not set(approved).intersection(outside) and set(approved).union(outside) == set(rows)
            and set(outside.values()) <= CLASSES, "missing or misclassified scope")
    ready, waiting, done, busy = [], {}, [], {}
    readers = set()

    def conflicts(row):
        return [name for name in row["resources"] if name in busy or name in readers] + [
            name for name in row.get("reads", []) if name in busy]

    def reserve(row):
        busy.update(dict.fromkeys(row["resources"], row["id"]))
        readers.update(row.get("reads", []))

    for key, row in rows.items():
        fields = row["resources"]
        require(isinstance(fields, list) and all(map(filled, fields)), "list shared resources")
        reads = row.get("reads", [])
        require(isinstance(reads, list) and all(map(filled, reads))
                and not set(reads).intersection(fields), "declare reads separately from writes")
        if row["status"] == "In Progress" or "**Active agent session**" in (row.get("description") or ""):
            require(not conflicts(row), "conflicting active resources")
            reserve(row)
    for key in approved:
        row = rows[key]
        require(isinstance(row["blockedBy"], list), "supply dependency IDs")
        if row["status"] == "Done":
            done.append(key)
        elif (row["status"] not in ("Todo", "Backlog") or row.get("assignee") or row.get("delegate")
              or "**Active agent session**" in (row.get("description") or "")):
            waiting[key] = "check assignment or current stage"
        else:
            deps = [k for k in row["blockedBy"] if rows.get(k, {}).get("status") != "Done"]
            blocked = conflicts(row)
            if deps or blocked:
                waiting[key] = {"dependencies": deps, "resources": blocked}
            else:
                ready.append(key)
                reserve(row)
    return dict(total=len(approved), done=done, waiting=waiting, ready=ready, outside=outside)


def timestamp(value):
    dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    require(dt.tzinfo is not None, "timestamps need a timezone")
    return dt.timestamp()


def metrics(data):
    """Measure wall time once, even when several T3 runs overlap."""
    start, end = timestamp(data["start"]), timestamp(data["end"])
    require(start < end, "invalid window")
    seen, periods = set(), []
    failed = 0
    for run in data["runs"]:
        key = run["runId"]
        require(filled(key) and key not in seen, "missing or duplicate run ID")
        seen.add(key)
        a, b = timestamp(run["startedAt"]), timestamp(run["completedAt"])
        require(a <= b, "negative run duration")
        if b > start and a < end:
            periods.append((max(start, a), min(end, b)))
            failed += run["status"] == "failed"
    cursor, active, total = start, 0, 0
    for a, b in sorted(periods):
        total += b - a
        active += max(0, b - max(a, cursor))
        cursor = max(cursor, b)
    return dict(elapsed=round(end - start, 3), active=round(active, 3),
                idle=round(end - start - active, 3), runSeconds=round(total, 3),
                runs=len(periods), failed=failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    for name in ("preflight", "worker"):
        cmd = commands.add_parser(name)
        cmd.set_defaults(handler=prepare, code=None)
        if name == "preflight":
            cmd.add_argument("code")
            cmd.add_argument("base")
        cmd.add_argument("sha")
        cmd.add_argument("run")
    for func in (metrics, status):
        commands.add_parser(func.__name__).set_defaults(handler=func)
    args = parser.parse_args()
    try:
        data = args if args.handler is prepare else json.load(sys.stdin)
        print(json.dumps(args.handler(data), indent=2))
    except (ValueError, KeyError, TypeError, AttributeError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Dispatch refused: {exc}")


if __name__ == "__main__":
    main()

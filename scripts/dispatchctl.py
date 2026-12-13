"""Compact dispatch commands. Supply JSON on stdin from the checkout root."""
import argparse
import json
import re
import subprocess
import sys

import factory
import milestone
from contract_gate import require
from milestone import git


def state():
    return dict(branch=git("branch", "--show-current"), sha=git("rev-parse", "HEAD"),
                tree=git("rev-parse", "HEAD^{tree}"),
                dirty=bool(git("status", "--porcelain", "--untracked-files=all")))


def run_check(*command):
    subprocess.run(command, check=True, stdout=sys.stderr)


def preflight(data):
    args = argparse.Namespace(code=data["milestone"], base=data["base"],
                              sha=data["sha"], run=data["run"])
    require(args.code, "milestone required")
    result = milestone.prepare(args)
    run_check(sys.executable, "-B", "-m", "unittest", "discover", "-s", "scripts")
    milestone.checkout(args.code, args.sha)
    return dict(**result, regressions="pass", git=state())


def ancestor(base, sha):
    require(re.fullmatch("[0-9a-f]{40}", base) and git("merge-base", base, sha) == base,
            "unrelated revision")


def integration(data, spec):
    """Check a manually assembled candidate. Never change refs or append a pass."""
    run = data["history"]
    require(run["flow"] == "milestone" and factory.replay(spec, run)["stage"] == "integrate",
            "integration is not next")
    sha = data["sha"]
    milestone.checkout(run["milestone"], sha)
    ancestor(run["events"][0]["base"], sha)
    pending = set(run["events"][-1]["issues"])
    for record in data["records"]:
        require(record["flow"] == "issue" and record["milestone"] == run["milestone"]
                and record["issue"] in pending, "wrong integration scope")
        result = factory.next_stage(spec, record)
        if result["stage"] == "handoff":
            ancestor(result["candidate"], sha)
        else:
            require(result["stage"] == "done" and record["events"][-1]["stage"] == "decision",
                    "missing independent checks")
        pending.remove(record["issue"])
    require(not pending, "missing issue histories")
    return verify(run["milestone"], sha)


def verify(code, sha):
    require(code, "milestone required")
    milestone.checkout(code, sha)
    run_check("ehosctl", "verify")
    milestone.checkout(code, sha)
    return dict(sha=sha, verified=True)


def dispatch(command, data):
    if command == "git":
        return state()
    if command == "preflight":
        return preflight(data)
    if command == "queue":
        return milestone.status(data)
    if command == "verify":
        return verify(data["milestone"], data["sha"])
    spec = factory.load()
    if command == "integrate":
        return integration(data, spec)
    require(command in ("next", "authorize"), "unknown command")
    return factory.replay(spec, data, release=command == "authorize")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["git", "preflight", "queue", "next", "authorize",
                                            "verify", "integrate"])
    command = parser.parse_args().command
    try:
        result = dispatch(command, {} if command == "git" else json.load(sys.stdin))
    except (ValueError, KeyError, TypeError, AttributeError, OSError, subprocess.CalledProcessError) as exc:
        # Never echo arbitrary payloads, local paths or external command output into JSON.
        print(json.dumps(dict(ok=False, command=command, error=type(exc).__name__)))
        return 1
    print(json.dumps(result, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())

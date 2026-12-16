"""Compact dispatch commands. Supply JSON on stdin from the checkout root."""
import argparse
import hashlib
import json
import os
from pathlib import Path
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
    factory.declarations.integrated(data["records"], sha)
    return verify(run["milestone"], sha)


def verify(code, sha):
    require(code, "milestone required")
    milestone.checkout(code, sha)
    run_check("ehosctl", "verify")
    milestone.checkout(code, sha)
    return dict(sha=sha, verified=True)


def clean(sha):
    current = state()
    require(not git("rev-parse", "--show-prefix") and current["branch"]
            and current["sha"] == sha and not current["dirty"], "wrong or dirty checkout")
    return current


def fingerprint(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def evidence(data, source):
    """Bind a lead-verified success reference to this exact execution context."""
    current = clean(data["sha"])
    fields = {k: data[k] for k in ("environment", "tool", "check", "scope")}
    require(all(factory.filled(v) for v in fields.values()), "missing evidence dimensions")
    require(type(source["exitCode"]) is int and source["exitCode"] == 0
            and factory.filled(source["report"]), "expected a passing report")
    local = {k: os.getenv(k) for k in ("MIX_ENV", "MIX_TEST_PARTITION", "MIX_DEPS_PATH",
                                      "MIX_BUILD_ROOT", "MIX_BUILD_PATH")}
    deps = Path(local["MIX_DEPS_PATH"] or "deps")
    local["dependencyHeads"] = {marker.parent.name: git("-C", str(marker.parent), "rev-parse", "HEAD")
                                for marker in deps.glob("*/.git")}
    key = fingerprint([str(Path.cwd()), local, current, fields, source["report"]])
    return dict(advisory=True, sha=current["sha"], tree=current["tree"], key=key,
                report=source["report"], exitCode=0)


def reuse(data):
    reference = data["reference"]
    expected = evidence(data, reference)
    require(expected == reference, "stale evidence")
    return expected


def resume(data, spec):
    run = data["history"]
    require(run["flow"] == "milestone", "expected milestone history")
    result = factory.replay(spec, run)
    current = clean(data["sha"])
    require(run["branch"] == current["branch"], "wrong milestone branch")
    events = run["events"]
    if events:
        ancestor(events[0]["base"], current["sha"])
    if result["stage"] in ("handoff", "gate", "done"):
        require(result["candidate"] == current["sha"], "stale integration")
    summary = dict(git=current, stage=result["stage"], requires=result.get("requires", []),
                   advisory=True)
    if "snapshot" in data:
        snapshot = data["snapshot"]
        briefs = [e for e in events if e["stage"] == "brief"]
        require(briefs and result["stage"] in ("dispatch", "integrate", "handoff", "gate")
                and set(briefs[-1]["issues"]) == set(snapshot["approved"]), "unapproved scope")
        summary["queue"] = milestone.status(snapshot)
    return summary


def brief(data, spec):
    run, role = data["history"], data["role"]
    require(run["flow"] == "issue" and role in ("review", "playtest"), "invalid role")
    result = factory.replay(spec, run)
    require(result["stage"] == role, "wrong independent check")
    sha = result["candidate"]
    clean(sha)
    if role == "playtest":
        # Recheck the reviewed build in the playtest checkout too.
        factory.replay(spec, {**run, "events": run["events"][:-1]})
    base = run["events"][1]["base"]
    context = {k: data[k] for k in ("acceptance", "failure", "retry", "findings")}
    require(all(factory.filled(v) and len(v.encode()) <= 1024 for v in context.values()),
            "expected one short summary per field")
    return dict(issue=run["issue"], role=role, sha=sha, diff=f"git diff {base} {sha} --",
                task=result["task"], **context,
                instructions="Fresh independent read-only session. Follow AGENTS.md. Check permissions, "
                             "failure and retry. Return SHA, session, pass/fail, evidence and repro steps.",
                requires=result["requires"], outcomes=result["to"])


def impact(run, spec):
    """Render the latest verified round for the lead to append in Linear."""
    factory.next_stage(spec, run)
    events = run["events"]
    require(events and events[-1]["stage"] in factory.REVIEWS, "expected a review")
    event = events[-1]
    rounds = [e for e in events if e["stage"] == event["stage"]]
    entry = event["impactLog"]
    result = "PASS" if event["outcome"] == "pass" else "OPEN"
    lines = [f"### {run['milestone']} · {run['issue']} · {event['stage']} {len(rounds)} · {result}",
             f"Reviewed `{event['sha']}` · {event['session']} · {event['outcome']}",
             f"Findings — {event['findings']}",
             f"Risk — {entry['risk']} · challenge by {entry.get('redSession', event['session'])}"]
    if len(rounds) > 1:
        lines.append(f"Previous review — `{rounds[-2]['sha']}`")
    for key in factory.IMPACT_FIELDS:
        if key == "diagram" and factory.mermaid(entry[key]):
            lines.append(f"```mermaid\n{entry[key]}\n```")
        elif key != "log":
            lines.append(f"**{key.title()}** — {entry[key]}")
    return dict(log=entry["log"], markdown="\n\n".join(lines))


def startup(data):
    """Normalize one first-response usage sample. Never forward provider payloads."""
    provider, role, usage = data["provider"], data["role"], data["usage"]
    require(provider in ("codex", "claude") and role in ("contract_review", "review", "playtest"),
            "unknown provider or role")

    def count(value):
        require(type(value) is int and value >= 0, "expected nonnegative integer")
        return value

    total = count(usage["input_tokens"])
    if provider == "codex":
        cached = count(usage["cached_input_tokens"])
        require(cached <= total, "invalid cache count")
    else:
        cached = count(usage["cache_read_input_tokens"])
        total += cached + count(usage["cache_creation_input_tokens"])
    return dict(provider=provider, role=role, startupMs=count(data["startupMs"]),
                inputTokens=total, cachedTokens=cached)


def dispatch(command, data):
    if command == "git":
        return state()
    if command == "preflight":
        return preflight(data)
    if command == "queue":
        return milestone.status(data)
    if command == "verify":
        return verify(data["milestone"], data["sha"])
    if command == "evidence":
        return evidence(data, data)
    if command == "reuse":
        return reuse(data)
    if command == "startup":
        return startup(data)
    spec = factory.load()
    if command == "impact":
        return impact(data, spec)
    if command == "brief":
        return brief(data, spec)
    if command == "resume":
        return resume(data, spec)
    if command == "integrate":
        return integration(data, spec)
    require(command in ("next", "authorize"), "unknown command")
    return factory.replay(spec, data, release=command == "authorize")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["git", "preflight", "queue", "next", "authorize",
                                            "verify", "integrate", "resume", "evidence", "reuse",
                                            "brief", "impact", "startup"])
    parser.add_argument("--html", type=Path, help="write a new standalone impact report")
    args = parser.parse_args()
    command = args.command
    if args.html and (command != "impact" or args.html.suffix != ".html"):
        parser.error("--html requires impact and a new .html file")
    try:
        data = {} if command == "git" else json.load(sys.stdin)
        result = dispatch(command, data)
        if args.html:
            renderer = Path(__file__).with_name("review.mjs")
            try:
                html = subprocess.check_output(["node", str(renderer)], input=json.dumps(data),
                                               text=True, stderr=subprocess.PIPE, timeout=30)
            except (OSError, subprocess.SubprocessError):
                sys.exit("Report failed. Check Node, npm ci --prefix scripts and Mermaid syntax.")
            with args.html.open("x", encoding="utf-8") as output:
                output.write(html)
    except (ValueError, KeyError, TypeError, AttributeError, OSError, subprocess.CalledProcessError) as exc:
        # Only fixed diagnostics can be shown. Some factory exceptions contain input.
        reasons = {"stale evidence", "wrong or dirty checkout", "unapproved scope",
                   "stale integration", "wrong milestone branch", "unrelated revision",
                   "missing independent checks", "wrong independent check",
                   "wrong revision", "dirty checkout", "missing evidence dimensions"}
        reason = str(exc) if str(exc) in reasons else "check the input and workflow stage"
        print(f"{command} refused: {reason}", file=sys.stderr)
        # Never echo arbitrary payloads, local paths or external command output into JSON.
        print(json.dumps(dict(ok=False, command=command, error=type(exc).__name__)))
        return 1
    print(json.dumps(result, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""Local milestone observations. Never authorize work or mutate a tracker."""
import argparse
from contextlib import closing
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import sys
import tempfile

from contract_gate import require
import milestone
import graphify_pilot as pilot

STAGES = {"lead", "plan", "impact", "specify", "validate", "contract_review", "build",
          "review", "red_team", "playtest", "integrate", "pr", "ci"}
FIELDS = {"runId", "issue", "stage", "attempt", "outcome", "model", "effort", "startedAt",
          "completedAt", "status", "tokens"}
COUNTERS = ("fresh", "cached", "output")
T3 = Path.home() / ".t3/userdata/statev2.sqlite"


def usage(path, key):
    """T3 turn totals include cache reads in input and reasoning in output."""
    try:
        db = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=1)
        try:
            rows = db.execute("""
                SELECT json_extract(t.payload_json, '$.turnTokenUsage.usageStatus'),
                       json_extract(t.payload_json, '$.turnTokenUsage.inputTokens'),
                       json_extract(t.payload_json, '$.turnTokenUsage.cachedInputTokens'),
                       json_extract(t.payload_json, '$.turnTokenUsage.outputTokens')
                FROM orchestration_v2_projection_run_attempts a
                LEFT JOIN orchestration_v2_projection_provider_turns t ON t.run_attempt_id=a.attempt_id
                WHERE a.run_id=?
            """, (key,)).fetchall()
        finally:
            db.close()
    except sqlite3.Error:
        return None
    if not rows:
        return None
    counts = dict.fromkeys(COUNTERS, 0)
    for status, total, cached, output in rows:
        if (status != "complete" or any(type(n) is not int or n < 0 for n in (total, cached, output))
                or cached > total):
            return None
        counts["fresh"] += total - cached
        counts["cached"] += cached
        counts["output"] += output
    return counts


def observe(row, path=T3):
    """The lead supplies classification. Recover only the named run's metadata."""
    key = row["runId"]
    if "startedAt" not in row:
        with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
            result = db.execute("""
                SELECT coalesce(json_extract(r.payload_json,'$.startedAt'), r.requested_at),
                       r.completed_at, r.status, json_extract(r.payload_json,'$.modelSelection.model'),
                       (SELECT json_extract(value,'$.value')
                        FROM json_each(r.payload_json,'$.modelSelection.options')
                        WHERE json_extract(value,'$.id')='reasoningEffort'),
                       group_concat(DISTINCT json_extract(t.payload_json,'$.model'))
                FROM orchestration_v2_projection_runs r
                LEFT JOIN orchestration_v2_projection_run_attempts a ON r.run_id=a.run_id
                LEFT JOIN orchestration_v2_projection_provider_turns t ON a.attempt_id=t.run_attempt_id
                WHERE r.run_id=? GROUP BY r.run_id
            """, (key,)).fetchone()
        require(result and result[1], "missing or unfinished T3 run")
        start, end, status, requested, effort, actual = result
        model = actual or requested or "unknown"
        row = dict(row, startedAt=start, completedAt=end, status=status,
                   model="mixed" if "," in model else model, effort=effort or "unknown")
    if "tokens" not in row:
        row = dict(row, tokens=usage(path, key))
    validate(row)
    return row


def validate(row):
    if "experiment" in row:
        pilot.validate(row["issue"], row["experiment"])
    require(set(row) - {"experiment"} == FIELDS, "unexpected or missing observation fields")
    require(re.fullmatch(r"[a-zA-Z0-9_.:%-]{1,1024}", row["runId"]), "invalid run ID")
    require(row["stage"] in STAGES, "unknown stage")
    if row["issue"] is None:
        require(row["stage"] in ("lead", "plan", "integrate", "pr", "ci"), "missing issue")
    else:
        require(row["stage"] != "lead" and re.fullmatch(r"GRO-[1-9][0-9]*", row["issue"]), "invalid issue")
    require(type(row["attempt"]) is int and row["attempt"] > 0, "invalid attempt")
    require(row["status"] in ("completed", "interrupted", "failed", "cancelled", "rolled_back"),
            "expected a finished run")
    require(row["outcome"] in ("pass", "fail", "limit", "blocked", "cancelled", "unknown"),
            "invalid outcome")
    require(row["outcome"] != "pass" or row["status"] == "completed", "unfinished success")
    require(re.fullmatch(r"[a-zA-Z0-9_.-]{1,96}", row["model"]), "invalid model")
    require(row["effort"] in ("low", "medium", "high", "xhigh", "default", "unknown"), "invalid effort")
    require(milestone.timestamp(row["startedAt"]) <= milestone.timestamp(row["completedAt"]),
            "negative duration")
    tokens = row["tokens"]
    if tokens is not None:
        require(set(tokens) == set(COUNTERS) and all(type(n) is int and n >= 0 for n in tokens.values()),
                "invalid token counts")


def save(directory, row):
    validate(row)
    target = directory / (hashlib.sha256(row["runId"].encode()).hexdigest() + ".json")
    publish(target, row)


def publish(target, row):
    directory = target.parent
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Publish a complete file once, including when two resume attempts overlap.
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        pending = Path(tmp) / "record"
        pending.write_text(json.dumps(row, sort_keys=True) + "\n")
        try:
            target.hardlink_to(pending)
        except FileExistsError:
            require(json.loads(target.read_text()) == row, "conflicting run or assignment, reconcile with recorded evidence")


def load(directory):
    return [json.loads(p.read_text()) for p in sorted(directory.glob("*.json"))]


def summarize(rows):
    known = [r["tokens"] for r in rows if r["tokens"] is not None]
    return dict(runs=len(rows), unknownUsage=len(rows) - len(known),
                knownTokens={key: sum(t[key] for t in known) for key in COUNTERS} if known else None,
                runSeconds=round(sum(milestone.timestamp(r["completedAt"]) -
                                     milestone.timestamp(r["startedAt"]) for r in rows), 3),
                retryRuns=sum(r["attempt"] > 1 for r in rows),
                repeatBuildAttempts=len({(r["issue"], r["attempt"]) for r in rows
                                         if r["stage"] == "build" and r["attempt"] > 1}),
                limits=sum(r["outcome"] == "limit" for r in rows),
                failedVerdicts=sum(r["outcome"] == "fail" for r in rows),
                outcomes=dict(Counter(r["outcome"] for r in rows)))


def report(rows, plan=None):
    require(rows, "no observations, check the milestone code and recover the ledger from evidence")
    for row in rows:
        validate(row)
    require(len({r["runId"] for r in rows}) == len(rows), "duplicate run ID")
    start = min((r["startedAt"] for r in rows), key=milestone.timestamp)
    end = max((r["completedAt"] for r in rows), key=milestone.timestamp)
    timing = milestone.metrics(dict(start=start, end=end, runs=rows)) if (
        milestone.timestamp(start) < milestone.timestamp(end)) else None

    def group(key):
        groups = {}
        for row in rows:
            groups.setdefault(key(row), []).append(row)
        return {k: summarize(v) for k, v in groups.items() if k is not None}

    comparison = pilot.compare(rows, summarize)
    if plan:
        for issue, config in plan.items():
            require(set(config) == pilot.CONFIG, "invalid pilot config")
            pilot.validate(issue, config)
        for row in rows:
            require(pilot.attach(dict(row), plan) == row, "missing pilot assignment")
        comparison["missingIssues"] = sorted(set(plan) - {r["issue"] for r in rows})
    return dict(graphify=comparison, start=start, end=end, time=timing, total=summarize(rows),
                issues=group(lambda r: r["issue"]), stages=group(lambda r: r["stage"]),
                models=group(lambda r: r["model"] + "/" + r["effort"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("code")
    parser.add_argument("action", nargs="?", choices=["assign", "record", "report", "export", "analyze"], default="report")
    args = parser.parse_args()
    require(re.fullmatch(r"[A-Z]+[0-9]+", args.code), "invalid milestone code")
    if args.action == "analyze":
        data = json.load(sys.stdin)
        require(data["milestone"] == args.code, "wrong milestone export")
        print(json.dumps(report(data["runs"], data.get("assignment")), sort_keys=True))
        return
    root = Path(milestone.git("rev-parse", "--show-toplevel"))
    directory = root / ".plans" / "milestone-review" / args.code
    manifest = directory / "pilot" / "assignment.json"
    plan = json.loads(manifest.read_text()) if manifest.exists() else {}
    if args.action == "assign":
        tasks = json.load(sys.stdin)
        result = pilot.assign(args.code, tasks)
        if not manifest.exists():
            require(not any(r["issue"] in tasks for r in load(directory)), "assign before recording")
        publish(manifest, result)
    elif args.action == "record":
        row = observe(pilot.attach(json.load(sys.stdin), plan))
        save(directory, row)
        result = row
    else:
        rows = load(directory)
        result = report(rows, plan)
        if args.action == "export":
            result = dict(milestone=args.code, runs=rows)
            if plan:
                result["assignment"] = plan
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except sqlite3.Error:
        sys.exit("T3 metadata unavailable. Supply sanitized run metadata manually.")
    except (ValueError, KeyError, TypeError, AttributeError, OSError) as exc:
        sys.exit(f"Review unavailable: {exc}")

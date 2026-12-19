"""Replay Linear history or authorize a build from a verified Git checkout."""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

import declarations
from contract_gate import ContractGate, STRUCTURED, authorize, filled, require, run_checks, verify_graph

ROOT = Path(__file__).resolve().parents[1] / ".factory"
TERMINALS = {"done", "halt"}
REVIEWS = ("contract_review", "review")
IMPACT_FIELDS = ("log", "changes", "consequences", "decision", "radius", "diagram",
                 "question", "answer", "simplicity", "verification")


def mermaid(value):
    return value.lstrip().startswith(("flowchart ", "graph ", "sequenceDiagram"))


def check_impact(event, gate, sessions, log):
    entry = event.get("impactLog")
    require(isinstance(entry, dict) and entry.get("sha") == event["sha"], "missing or stale impactLog")
    for field in IMPACT_FIELDS:
        require(filled(entry.get(field)), f"impactLog needs {field}")
    require(re.fullmatch(r"https://linear[.]app/empoweredhouse/(?:project/[^/\s]+/)?document/[^\s#]+",
                         entry["log"]) and log in (None, entry["log"]), "use one Linear impact log")
    require(mermaid(entry["diagram"]) or entry["diagram"].startswith(entry["log"] + "#"),
            "provide Mermaid or a previous diagram link")
    broad = entry.get("risk") == "broad"
    require(broad or (entry.get("risk") == "local" and not gate.changes),
            "declare local or broad risk, contract changes require broad")
    if broad or "redSession" in entry:
        red = entry.get("redSession")
        require(filled(red) and red not in sessions and red != event["session"], "independent red team required")
        sessions.add(red)
    return entry["log"]


def validate(spec):
    require(spec["version"] == 1 and set(spec["flows"]) == {"milestone", "issue"},
            "unsupported definition")
    require(type(spec["reviewLimit"]) is int and spec["reviewLimit"] > 0, "invalid retry limit")
    weights = spec["weights"]
    require(all(type(w) is int and w > 0 for w in weights.values()) and sum(weights.values()) == 100,
            "weights must total 100")
    for worker in spec["workers"].values():
        require(filled(worker["model"]) and filled(worker["task"]), "invalid worker")
    milestone = spec["flows"]["milestone"]
    require({"brief", "scenarios", "issues"} <= set(milestone["brief"]["requires"])
            and "issues" in milestone["dispatch"]["requires"], "missing approved scope")
    verify_graph(spec["flows"]["issue"])
    for stage in REVIEWS:
        require("impactLog" in spec["flows"]["issue"][stage]["requires"], "missing impactLog gate")
    for name, stages in spec["flows"].items():
        require("prepare" in stages and not TERMINALS.intersection(stages), name)
        reachable = {"prepare"}
        exits = {"done"}
        for stage, rule in stages.items():
            require(rule["worker"] in spec["workers"], f"unknown worker at {stage}")
            fields = rule["requires"]
            require(isinstance(fields, list) and fields and all(map(filled, fields)), stage)
            require("pass" in rule["to"] and set(rule["to"].values()) <= stages.keys() | TERMINALS,
                    f"invalid transition at {stage}")
        for _ in stages:
            for stage, rule in stages.items():
                targets = set(rule["to"].values())
                if stage in reachable:
                    reachable.update(targets)
                if targets & exits:
                    exits.add(stage)
        require(stages.keys() <= reachable & exits, f"unreachable or trapped stage in {name}")


def load():
    spec = json.loads((ROOT / "factory.json").read_text())
    validate(spec)
    return spec


def score(spec, card):
    for field in ("acceptance", "checks", "review", "recovery", "contract", "docs", "integration"):
        require(filled(card.get(field)), f"missing evidence for {field}")
    require(re.fullmatch("[0-9a-f]{40}", card.get("integratedSha", "")), "missing integrated SHA")
    require(card.get("claims") == [], "close outstanding sessions before handoff")
    require(card.get("unresolved") == [], "open acceptance items or review findings")
    evidence = card["evidence"]
    require(type(evidence["ui"]) is bool, "declare whether UI changed")
    fields = ("desktop", "narrow", "keyboard", "pointer") if evidence["ui"] else ("reason", "log")
    for key in fields:
        require(filled(evidence.get(key)), f"missing {key} evidence")
    ratings = card["ratings"]
    require(ratings.keys() == spec["weights"].keys(), "missing or unknown rating")
    require(all(type(v) is int and 0 <= v <= 5 for v in ratings.values()), "expected ratings 0–5")
    return sum(ratings[k] * weight for k, weight in spec["weights"].items()) / 5


def next_stage(spec, run):
    code = run["milestone"]
    require(re.fullmatch(r"[A-Z]+[0-9]+", code) and run["branch"] == "milestone/" + code.lower(),
            "expected one milestone and its dedicated branch")
    flow = run["flow"]
    if flow == "issue":
        require(re.fullmatch(r"GRO-[1-9][0-9]*", run["issue"]), "invalid Growth issue")
    gate = ContractGate(run.get("issue"), code)
    stages = spec["flows"][flow]
    stage = "prepare"
    candidate = None
    failures = 0
    sessions = set()
    log = None
    quality = None
    issues = set()
    require(isinstance(run["events"], list), "events must be ordered")
    for event in run["events"]:
        require(stage in stages and event["stage"] == stage, f"expected {stage}")
        rule = stages[stage]
        outcome = event["outcome"]
        require(outcome != "limit", "limit is automatic")
        require(outcome in rule["to"], f"invalid outcome at {stage}")
        for key in rule["requires"]:
            if flow == "issue" and key in STRUCTURED.get(stage, ()):
                continue
            if key == "impactLog":
                log = check_impact(event, gate, sessions, log)
                continue
            if key == "issues":
                ids = event[key]
                require(isinstance(ids, list) and ids and len(set(ids)) == len(ids)
                        and all(re.fullmatch(r"GRO-[1-9][0-9]*", i) for i in ids),
                        "expected unique Growth issue IDs")
                if stage == "brief":
                    issues = set(ids)
                else:
                    require(set(ids) == issues, "dispatch differs from the approved brief")
                continue
            if key == "records":
                check_records(spec, run, issues, candidate, event[key])
                continue
            if key == "card":
                quality = score(spec, event[key])
                continue
            if key == "claims":
                claims = event.get(key)
                require(isinstance(claims, list) and len(claims) == 1 and filled(claims[0]),
                        "exactly one verified claim required")
                continue
            if key == "blockers":
                require(event.get(key) == [], "unresolved dependencies")
                continue
            require(filled(event.get(key)), f"{stage} needs {key}")
            if key in ("base", "sha"):
                require(re.fullmatch("[0-9a-f]{40}", event[key]), "full SHA required")
        if flow == "issue":
            if stage == "specify" and event.get("mode") == "existing_command":
                require((code, run["issue"]) == ("B2", "GRO-80"), "unapproved existing command scope")
            gate.apply(event)
            if stage == "review" and outcome == "pass" and declarations.opted_in(run):
                require(filled(event.get("fixtureReview")), "record independent API fixture review")
        if stage in ("integrate", "build"):
            candidate = event["sha"]
        elif stage in ("review", "playtest", "handoff"):
            require(event["sha"] == candidate, "stale candidate")
        if stage in ("build", "scenarios"):
            sessions.add(event["session"])
        if stage in (*REVIEWS, "playtest"):
            require(event["session"] not in sessions, "use a fresh independent session")
            sessions.add(event["session"])
            if outcome == "fail":
                failures += 1
                if failures >= spec["reviewLimit"]:
                    outcome = "limit"
        if stage == "escalate":
            failures = 0
        stage = rule["to"][outcome]
    if stage in TERMINALS:
        return {"stage": stage, "candidate": candidate, "quality": quality}
    rule = stages[stage]
    routes = dict(rule["to"])
    if "limit" in routes:
        escalation = routes.pop("limit")
        if failures + 1 >= spec["reviewLimit"]:
            routes["fail"] = escalation
    checkpoint = gate.assignment() if stage == "build" else {}
    return {"stage": stage, "candidate": candidate, "failures": failures, **rule, **checkpoint,
            "to": routes,
            **spec["workers"][rule["worker"]]}


def check_records(spec, run, issues, candidate, records):
    require(isinstance(records, list) and len(records) == len(issues), "missing or duplicate issue")
    seen = set()
    logs = set()
    for record in records:
        require(record["flow"] == "issue" and record["milestone"] == run["milestone"],
                "wrong issue scope")
        require(next_stage(spec, record)["stage"] == "done", "unfinished issue")
        logs.update(e["impactLog"]["log"] for e in record["events"] if e["stage"] in REVIEWS)
        require(len(logs) <= 1, "use one milestone impact log")
        last = record["events"][-1]
        if last["stage"] != "decision":
            require(last["card"]["integratedSha"] == candidate, "stale integration evidence")
        seen.add(record["issue"])
    require(seen == issues, "issue list differs from dispatch")


def replay(spec, history, *, release=False):
    result = next_stage(spec, history)
    if release:
        if result.get("patch"):
            declarations.authorize_patch(history, result)
        else:
            authorize(result)
            if result["base"] != result["contractBase"]:
                run_checks()
                authorize(result)
        result["authorized"] = True
    elif result["stage"] == "build":
        result = {"stage": "build", "authorized": False, "base": result["base"],
                  "contractBase": result["contractBase"], "candidate": result["candidate"],
                  "action": "Run authorize in the clean worker checkout before dispatch."}
    elif result["stage"] in ("review", "handoff") and declarations.opted_in(history):
        declarations.verify_build(history, result["candidate"])
    elif result["stage"] == "review":
        # Check the submitted build against the same checkpoint before review.
        start = next_stage(spec, {**history, "events": history["events"][:-1]})
        authorize({**start, "candidate": result["candidate"]})
        evidence = declarations.protected_diff(start["contractBase"], result["candidate"])
        if evidence:
            result["protectedDiff"] = evidence
    elif history["flow"] == "milestone" and result["stage"] == "gate":
        records = history["events"][-1]["records"]
        declarations.integrated(records, result["candidate"])
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["validate", "next", "score", "authorize", "package", "declare", "apply", "seal"])
    parser.add_argument("--files")
    args = parser.parse_args()
    try:
        spec = load()
        result = {"valid": True}
        if args.command in ("next", "authorize", "package", "declare", "apply", "seal"):
            history = json.load(sys.stdin, object_pairs_hook=declarations.unique_keys)
            if args.command in ("next", "authorize"):
                result = replay(spec, history, release=args.command == "authorize")
            else:
                result = next_stage(spec, history)
            if args.command == "package":
                require(result["stage"] == "scenarios" and args.files, "expected approved scope and --files")
                result = declarations.package(history, args.files)
            elif args.command == "declare":
                require(result["stage"] == "validate" and history["flow"] == "issue"
                        and declarations.opted_in(history),
                        "expected approved declaration scenarios")
                result = declarations.declaration(history)
            elif args.command in ("apply", "seal"):
                require(result["stage"] == "build" and result.get("patch"), "no declaration build")
                if args.command == "apply":
                    declarations.apply_patch(history, result)
                    result = {"applied": result["patch"]}
                else:
                    result = {"checkedTree": declarations.seal(history, result)}
        elif args.command == "score":
            result = {"quality": score(spec, json.load(sys.stdin))}
        print(json.dumps(result, indent=2))
    except (ValueError, KeyError, TypeError, AttributeError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Dispatch refused: {exc}")


if __name__ == "__main__":
    main()

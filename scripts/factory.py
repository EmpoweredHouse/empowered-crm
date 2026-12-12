"""Replay a Linear dispatch history without writing to Linear or starting agents."""
import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / ".factory"
TERMINALS = {"done", "halt"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def filled(value):
    return isinstance(value, str) and bool(value.strip())


def validate(spec):
    require(spec["version"] == 1 and set(spec["flows"]) == {"milestone", "issue"},
            "unsupported definition")
    for worker in spec["workers"].values():
        require(filled(worker["model"]) and filled(worker["task"]), "invalid worker")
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


def next_stage(spec, run):
    code = run["milestone"]
    require(re.fullmatch(r"[A-Z]+[0-9]+", code) and run["branch"] == "milestone/" + code.lower(),
            "expected one milestone and its dedicated branch")
    flow = run["flow"]
    if flow == "issue":
        require(re.fullmatch(r"GRO-[1-9][0-9]*", run["issue"]), "invalid Growth issue")
    stages = spec["flows"][flow]
    stage = "prepare"
    candidate = None
    require(isinstance(run["events"], list), "events must be ordered")
    for event in run["events"]:
        require(stage in stages and event["stage"] == stage, f"expected {stage}")
        rule = stages[stage]
        outcome = event["outcome"]
        require(outcome in rule["to"], f"invalid outcome at {stage}")
        for key in rule["requires"]:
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
        if stage in ("integrate", "build"):
            candidate = event["sha"]
        elif "sha" in rule["requires"]:
            require(event["sha"] == candidate, "stale candidate")
        stage = rule["to"][outcome]
    if stage in TERMINALS:
        return {"stage": stage}
    rule = stages[stage]
    return {"stage": stage, "candidate": candidate, **rule, **spec["workers"][rule["worker"]]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["validate", "next"])
    args = parser.parse_args()
    try:
        spec = load()
        result = next_stage(spec, json.load(sys.stdin)) if args.command == "next" else {"valid": True}
        print(json.dumps(result, indent=2))
    except (ValueError, KeyError, TypeError, AttributeError, OSError) as exc:
        sys.exit(f"Dispatch refused: {exc}")


if __name__ == "__main__":
    main()

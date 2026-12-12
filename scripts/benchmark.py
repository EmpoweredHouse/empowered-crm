"""Plan matched historical trials and compare one complete batch of observations."""
import argparse
import json
import math
import re
import statistics
import subprocess
import sys

from factory import ROOT, filled, require


def load():
    suite = json.loads((ROOT / "benchmarks/crm.json").read_text())
    require(suite["tasks"] and len(suite["variants"]) >= 2, "need tasks and comparison variants")
    for config in suite["variants"].values():
        require(filled(config["model"]) and filled(config["effort"]), "missing model settings")
    for task in suite["tasks"].values():
        require(re.fullmatch("[0-9a-f]{40}", task["base"]), "pin a full starting SHA")
        require(filled(task["prompt"]) and filled(task["acceptance"]), "incomplete task")
        require(task["tests"] and all(re.fullmatch(r"test/[a-z_0-9/]+\.exs", t)
                                      for t in task["tests"]), "missing or invalid tests")
    return suite


def jobs(suite):
    for name, task in suite["tasks"].items():
        for variant, config in suite["variants"].items():
            yield {
                "identity": dict(task=name, variant=variant, base=task["base"], **config),
                "prompt": task["prompt"],
                "acceptance": task["acceptance"],
                "verify": ["mise", "exec", "--", "mix", "test", *task["tests"]],
            }


def verify_refs(suite):
    for task in suite["tasks"].values():
        for path in task["tests"]:
            subprocess.run(["git", "cat-file", "-e", task["base"] + ":" + path],
                           cwd=ROOT.parent, check=True)


def check_observation(row):
    require(type(row["accepted"]) is bool and filled(row["evidence"]), "missing result or evidence")
    for key in ("reviews", "interventions", "defects", "design"):
        require(type(row[key]) is int and row[key] >= 0, f"invalid {key}")
    require(row["design"] <= 5, "invalid design score")
    for key in ("seconds", "costUsd"):
        value = row[key]
        if key == "costUsd" and value is None:
            continue
        require(type(value) in (float, int) and math.isfinite(value) and value >= 0,
                f"invalid {key}")
    require(row["seconds"] > 0 and (not row["accepted"] or row["reviews"] > 0),
            "missing elapsed time or acceptance review")


def summarize(rows):
    accepted = sum(row["accepted"] for row in rows)
    first = sum(row["accepted"] and row["reviews"] == 1 for row in rows)
    costs = [row["costUsd"] for row in rows]
    return {
        "trials": len(rows),
        "acceptedPct": 100 * accepted / len(rows),
        "firstPassPct": 100 * first / len(rows),
        "meanSeconds": statistics.mean(row["seconds"] for row in rows),
        "costPerAcceptedUsd": sum(costs) / accepted if accepted and None not in costs else None,
        "meanReviews": statistics.mean(row["reviews"] for row in rows),
        "humanInterventions": sum(row["interventions"] for row in rows),
        "regressions": sum(row["defects"] for row in rows),
        "meanDesign": statistics.mean(row["design"] for row in rows),
    }


def report(suite, rows):
    expected = {(i["task"], i["variant"]): i for i in (job["identity"] for job in jobs(suite))}
    groups = {name: [] for name in suite["variants"]}
    for row in rows:
        identity = expected.pop((row["task"], row["variant"]), None)
        require(identity and all(row[k] == v for k, v in identity.items()),
                "duplicate, unknown or mismatched trial")
        check_observation(row)
        groups[row["variant"]].append(row)
    require(not expected, "incomplete batch")
    return {variant: summarize(group) for variant, group in groups.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["plan", "report"])
    args = parser.parse_args()
    try:
        suite = load()
        if args.command == "plan":
            verify_refs(suite)
            result = list(jobs(suite))
        else:
            result = report(suite, json.load(sys.stdin))
        print(json.dumps(result, indent=2, allow_nan=False))
    except (ValueError, KeyError, TypeError, AttributeError, OSError, OverflowError,
            subprocess.CalledProcessError) as exc:
        sys.exit(f"Benchmark refused: {exc}")


if __name__ == "__main__":
    main()

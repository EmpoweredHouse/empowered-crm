"""Issue-level assignment and sanitized Graphify observations."""
from collections import Counter, defaultdict
import hashlib
import re
from statistics import median

from contract_gate import require
import milestone

TASK = {"taskType", "complexity"}
CONFIG = TASK | {"graphifyAssigned"}
USE = {"graphifyUsed", "graphifyQueries", "graphifyFallbacks", "graphifyRevision", "graphifyBuildMs"}


def check_task(issue, task):
    require(isinstance(issue, str) and re.fullmatch("GRO-[1-9][0-9]*", issue), "invalid pilot issue")
    require(task["taskType"] in ("ui", "contract", "backend", "integration", "infra"), "invalid task type")
    require(task["complexity"] in ("low", "medium", "high"), "invalid complexity")


def assign(code, tasks):
    require(isinstance(tasks, dict) and tasks, "expected tasks by issue")
    groups = defaultdict(list)
    for issue, task in tasks.items():
        require(isinstance(task, dict) and set(task) == TASK, "invalid pilot task")
        check_task(issue, task)
        groups[task["taskType"], task["complexity"]].append(issue)

    def rank(issue):
        return hashlib.sha256(f"{code}/{issue}".encode()).digest()

    # Rotate the extra seat across odd-sized strata, including singletons.
    ordered = [i for key in sorted(groups) for i in sorted(groups[key], key=rank)]
    return {i: dict(tasks[i], graphifyAssigned=bool((n + rank("start")[0]) % 2))
            for n, i in enumerate(ordered)}


def validate(issue, exp):
    require(isinstance(exp, dict) and set(exp) in (CONFIG, CONFIG | USE), "invalid experiment fields")
    check_task(issue, exp)
    require(type(exp["graphifyAssigned"]) is bool, "invalid assignment")
    if set(exp) == CONFIG:
        return
    require(exp["graphifyAssigned"], "control cannot use Graphify")
    for field in ("graphifyQueries", "graphifyFallbacks", "graphifyBuildMs"):
        require(type(exp[field]) is int and exp[field] >= 0, "invalid graph counter")
    require(exp["graphifyUsed"] is (exp["graphifyQueries"] > 0), "inconsistent use")
    require(re.fullmatch("[a-f0-9]{40}", exp["graphifyRevision"]), "invalid graph revision")


def attach(row, plan):
    config = plan.get(row["issue"])
    if config is not None:
        exp = row.get("experiment", {})
        require(isinstance(exp, dict) and all(exp.get(k, v) == v for k, v in config.items()),
                "assignment conflict")
        row["experiment"] = {**config, **exp}
    elif plan:
        require("experiment" not in row, "issue outside frozen pilot")
    return row


def compare(rows, summarize):
    arms = {"on": [], "off": []}
    seen = {}
    missing = 0
    for row in rows:
        issue = row["issue"]
        if issue is None:
            continue
        exp = row.get("experiment", {})
        config = {k: exp[k] for k in CONFIG} if exp else None
        require(seen.setdefault(issue, config) == config, "inconsistent issue assignment")
        if config:
            arms["on" if exp["graphifyAssigned"] else "off"].append(row)
        else:
            missing += 1

    def stats(batch):
        total = summarize(batch)
        issues = defaultdict(list)
        for row in batch:
            issues[row["issue"]].append(row)
        count = len(issues)
        totals = total["knownTokens"]
        averages = None
        if totals and not total["unknownUsage"]:
            averages = {k: round(v / count, 2) for k, v in totals.items()}
        durations = [max(milestone.timestamp(r["completedAt"]) for r in runs)
                     - min(milestone.timestamp(r["startedAt"]) for r in runs)
                     for runs in issues.values()]
        measured = [r["experiment"] for r in batch if "graphifyUsed" in r["experiment"]]
        return dict(total, issues=count, tokensPerIssue=averages,
                    models=dict(Counter(r["model"] + "/" + r["effort"] for r in batch)),
                    medianObservedSeconds=median(durations) if durations else None,
                    unknownUse=sum(r["experiment"]["graphifyAssigned"] for r in batch) - len(measured),
                    usedRuns=sum(e["graphifyUsed"] for e in measured),
                    queries=sum(e["graphifyQueries"] for e in measured),
                    fallbacks=sum(e["graphifyFallbacks"] for e in measured),
                    buildMs=sum(e["graphifyBuildMs"] for e in measured))

    def breakdown(batch, key):
        groups = defaultdict(list)
        for row in batch:
            groups[key(row)].append(row)
        return {k: stats(v) for k, v in groups.items()}

    result = {"unassignedRuns": missing}
    for arm, batch in arms.items():
        result[arm] = dict(stats(batch), stages=breakdown(batch, lambda r: r["stage"]),
                           strata=breakdown(batch, lambda r: r["experiment"]["taskType"] +
                                            "/" + r["experiment"]["complexity"]))
    result["observedSavingsPct"] = {}
    on, off = result["on"]["strata"], result["off"]["strata"]
    for key in on.keys() & off.keys():
        treatment, control = on[key]["tokensPerIssue"], off[key]["tokensPerIssue"]
        if treatment and control:
            result["observedSavingsPct"][key] = {
                name: round(100 * (1 - treatment[name] / value), 2) if value else None
                for name, value in control.items()
            }
    return result

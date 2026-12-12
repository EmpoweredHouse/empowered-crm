"""Plan minimal Linear connector calls and check their readback. Never handles credentials."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import re
import sys

from contract_gate import require, filled

PROJECT = "131e4d00-375b-4453-9255-dd18603cc2a1"
ACTIVE_LABEL = "Agent active"
MARKER = "**Active agent session**"
LINK = r"\[[^\[\]\n]+\]\(<?t3-thread://[^\s<>()]+>?\)"


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def normalize(text):
    # Linear can wrap Markdown destinations in angle brackets.
    return re.sub(r"\(<(t3-thread://[^>]+)>\)", r"(\1)", text)


def snapshot(data, key):
    row = data["issue"]
    require(row["projectId"] == PROJECT and row["id"] == key and
            re.fullmatch(r"GRO-[1-9][0-9]*", key), "wrong CRM issue")
    require(isinstance(data["comments"], list) and not data.get("hasNextPage"),
            "read all comment pages")
    require(isinstance(row.get("labels"), list), "read issue labels")
    desc = row["description"] or ""
    if MARKER not in desc:
        return row, "", desc
    parts = desc.split("\n\n", 2)
    require(desc.count(MARKER) == 1 and len(parts) >= 2 and parts[0] == MARKER and "\n" not in parts[1],
            "ambiguous session marker")
    if len(parts) == 2:
        return row, desc, ""
    return row, MARKER + "\n\n" + parts[1] + "\n\n", parts[2]


def assigned(row):
    return any(row.get(field) for field in ("assignee", "assigneeId", "delegate", "delegateId"))


def plan(request, data):
    key, run, action = request["issue"], request["run"], request["action"]
    row, old, body = snapshot(data, key)
    require(re.fullmatch(r"[A-Za-z0-9_-]+", run), "invalid run")
    require(not old or old.startswith(f"{MARKER}\n\n{run} · "), "another active session")
    require(action in ("claim", "bind", "evidence", "complete"), "unknown action")
    state, new = row["status"], old
    require(state in ("Todo", "Backlog", "In Review", "In Progress"), "inactive issue")
    summary = request["summary"]
    require(filled(summary), "supply sanitized summary")
    require(action == "complete" or not assigned(row), "assigned issue")
    if action == "claim":
        role, model, link = request["role"], request["model"], request["link"]
        require(all(filled(v) and "\n" not in v and " · " not in v for v in (role, model))
                and re.fullmatch(LINK, link), "invalid claim")
        state = "In Review" if role in ("reviewer", "playtester") else "In Progress"
        summary = f"{role} · {model} · {link}\n\n{summary}"
        if old:
            require(normalize(old).rstrip().endswith(f" · {role} · {model} · {normalize(link)}"),
                    "different claim or already bound")
        else:
            require(row["status"] != "In Progress", "reconcile active work first")
            now = datetime.now(timezone.utc).isoformat(timespec="seconds")
            new = f"{MARKER}\n\n{run} · {now} · {role} · {model} · {link}\n\n"
    elif action == "bind":
        child = request["child"]
        require(old and re.fullmatch(LINK, child), "missing claim or child")
        if " · Child " in old:
            require(normalize(old).rstrip().endswith(" · Child " + normalize(child)),
                    "another child already bound")
        else:
            new = old.rstrip() + " · Child " + child + "\n\n"
        summary = child + "\n\n" + summary
    elif action == "evidence":
        require(old and re.fullmatch("[a-f0-9]{40}", request["sha"]), "claim and SHA required")
        summary = request["sha"] + "\n\n" + summary
    else:
        state = request["state"]
        require(state in ("Todo", "In Review"), "acceptance requires separate verification")
        if assigned(row):
            state = row["status"]
        new = ""
        summary = state + "\n\n" + summary

    # Post the history first. A retry can finish an interrupted patch without duplicating it.
    tag = f"Dispatch {run} {action} {digest(normalize(summary))[:16]}"
    recorded = any(c["body"].partition("\n")[0] == tag for c in data["comments"])
    require(old or action == "claim" or (recorded and row["status"] == state and action == "complete"),
            "missing active session")
    if action == "claim" and not old:
        require(not any(c["body"].startswith(f"Dispatch {run} complete ") for c in data["comments"]),
                "closed run ID")
    calls = {"expected": dict(issue=key, marker=normalize(new), body=digest(body), state=state, tag=tag)}
    if not recorded:
        date = datetime.now(timezone.utc).date()
        calls["save_comment"] = dict(issueId=key, body=f"{tag}\n\n{date} UTC · {summary}")
    if old != new:
        patch = (dict(op="replace", old_string=old, new_string=new) if old
                 else dict(op="prepend", text=new))
        calls["save_issue"] = dict(id=key, patch=[patch])
        if row["status"] != state:
            calls["save_issue"]["state"] = state
    if bool(new) != (ACTIVE_LABEL in row["labels"]):
        require(new or old, "reconcile orphaned active label")
        change = calls.setdefault("save_issue", dict(id=key))
        change["addLabels" if new else "removeLabels"] = [ACTIVE_LABEL]
    return calls


def verify(expected, data):
    row, marker, body = snapshot(data, expected["issue"])
    require(not expected["marker"] or not assigned(row), "assigned issue")
    require(normalize(marker).rstrip() == expected["marker"].rstrip() and digest(body) == expected["body"]
            and row["status"] == expected["state"], "Linear issue changed, reconcile before continuing")
    require((ACTIVE_LABEL in row["labels"]) == bool(marker), "agent label disagrees with marker")
    matches = [c["id"] for c in data["comments"] if c["body"].partition("\n")[0] == expected["tag"]]
    require(len(matches) == 1, "missing or duplicate history comment")
    return {"verified": True, "comment": matches[0]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["claim", "bind", "evidence", "complete", "verify"])
    action = parser.parse_args().action
    try:
        payload = json.load(sys.stdin)
        if action == "verify":
            result = verify(payload["expected"], payload["snapshot"])
        else:
            result = plan({**payload["request"], "action": action}, payload["snapshot"])
        print(json.dumps(result, ensure_ascii=False))
    except (ValueError, KeyError, TypeError, AttributeError) as exc:
        sys.exit(f"Session refused: {exc}")

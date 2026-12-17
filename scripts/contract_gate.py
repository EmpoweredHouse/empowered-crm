"""Contract-first invariants for the issue workflow."""
import re
import subprocess
import sys

TASK_COMMANDS = {"create_task", "edit_task"}
TASK_RULE = "valid_task_deadline"
TASK_PROPOSAL = "GRO-80 v1 · 2026-12-17 · Task deadline kind"
PATCH_MODES = ("declaration", "existing_command")
OWNER = {"command", "command_name", "command_fields", "by", "publication", "promise", "deadline"}
IMPACTS = OWNER | {"actor", "event", "invariant", "query", "domain", "read_model", "rule"}
CHECKS = {
    "compile": ["compile", "--warnings-as-errors"],
    "contract": ["ehos_contract.check"],
    "schema": ["ehos_contract.schema", "--check"],
    "scenarios": ["test", "test/crm/contracts"],
}
CONTRACT_PATHS = ("lib/crm/domain.ex", "lib/crm/contracts", "ehos_contract.lock")
STRUCTURED = {
    "impact": {"changes"}, "specify": {"commands", "invariants"},
    "scenarios": {"success", "rejected"}, "validate": {"checks"},
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def filled(value):
    return isinstance(value, str) and bool(value.strip())


def names(event, key):
    values = event.get(key)
    require(isinstance(values, list) and all(map(filled, values)) and
            len(set(values)) == len(values), f"expected distinct names in {key}")
    return set(values)


def query_inputs(spec):
    commands = names(spec, "commands")
    queries = names({"queries": spec.get("queries", [])}, "queries")
    require(commands.isdisjoint(queries), "command/query collision")
    inputs = spec.get("queryInputs", {})
    require(isinstance(inputs, dict) and inputs.keys() <= queries, "unexpected query inputs")
    for name in commands | queries:
        require(re.fullmatch("[a-z][a-z0-9_]*", name), "invalid capability name")
    for params in inputs.values():
        require(isinstance(params, dict) and all(
            re.fullmatch("[a-z][a-z0-9_]*", key) and filled(value)
            and re.fullmatch("[a-zA-Z0-9_.: +@-]+", value)
            for key, value in params.items()), "expected synthetic query inputs")
    return {name: inputs.get(name, {}) for name in sorted(queries)}


def task_pairs(event):
    success, refused = event.get("success"), event.get("rejected")
    require(isinstance(success, dict) and success.keys() == TASK_COMMANDS
            and isinstance(refused, dict) and refused.keys() == TASK_COMMANDS
            and all(isinstance(pair, dict) and pair.keys() == {TASK_RULE} for pair in refused.values()),
            "expected one success and one named refusal per task command")
    titles = [*success.values(), *(pair[TASK_RULE] for pair in refused.values())]
    require(all(map(filled, titles)) and len(set(titles)) == 4, "ambiguous task scenarios")
    return [[cmd, success[cmd], None, True] for cmd in TASK_COMMANDS] + [
        [cmd, refused[cmd][TASK_RULE], TASK_RULE, False] for cmd in TASK_COMMANDS]


def reviewed_models(event):
    values = {key: event.get(key) for key in ("beforeModel", "afterModel")}
    require(all(filled(v) and re.fullmatch("[0-9a-f]{64}", v) for v in values.values())
            and values["beforeModel"] != values["afterModel"], "expected both distinct model digests")
    return values


def verify_graph(stages):
    # A worker assignment itself grants access, even before an event is submitted.
    for name, rule in stages.items():
        require((name == "build") == (rule["worker"] == "builder"), "invalid builder assignment")
        for outcome, target in rule["to"].items():
            if target == "build":
                require((name, outcome) in {("impact", "pass"), ("contract_review", "pass"),
                        ("review", "fail"), ("playtest", "fail"), ("escalate", "pass")},
                        f"unprotected build route from {name}")
    mandatory = {
        "impact": {"base", "assessment"}, "specify": {"proposal", "replay"},
        "owner": {"proposal", "owner", "human"},
        "scenarios": {"proposal", "sha", "session"}, "validate": {"sha", "report"},
        "contract_review": {"sha", "session", "findings"}, "build": {"contractBase"},
    }
    for stage, keys in mandatory.items():
        keys = keys | STRUCTURED.get(stage, set())
        require(keys <= set(stages[stage]["requires"]), f"missing {stage} evidence")


class ContractGate:
    def __init__(self):
        self.base = self.approved = self.revision = self.proposal = None
        self.changes = set()
        self.patch = None
        self.owner_approved = self.validated = False

    def apply(self, event):
        stage, outcome = event["stage"], event["outcome"]
        if stage == "impact":
            self.base = event["base"]
            self.changes = names(event, "changes")
            require(self.changes <= IMPACTS and bool(self.changes) == (outcome == "change"),
                    "declare valid contract changes or document no impact")
            self.approved = None if self.changes else self.base
        elif stage == "specify":
            self.approved = self.revision = None
            self.owner_approved = self.validated = False
            self.proposal = event["proposal"]
            self.patch = None
            self.mode = event.get("mode", "commit")
            require(self.mode in ("commit", *PATCH_MODES), "unknown contract mode")
            self.commands = names(event, "commands")
            self.invariants = names(event, "invariants")
            require(bool(self.commands) == ("command" in self.changes), "name every new command")
            require(bool(self.invariants) == ("invariant" in self.changes), "name every new invariant")
            if self.mode == "existing_command":
                require(self.changes == {"command_fields", "event", "read_model", "invariant"}
                        and self.proposal == TASK_PROPOSAL and self.invariants == {TASK_RULE}
                        and names(event, "changedCommands") == TASK_COMMANDS and not query_inputs(event),
                        "expected approved task deadline changes only")
            else:
                require("changedCommands" not in event, "changedCommands requires existing_command")
            if self.mode == "declaration":
                require(self.commands and bool(query_inputs(event)) == ("query" in self.changes),
                        "name every new query alongside new commands")
            if outcome == "internal":
                require(not self.changes & OWNER, "process-owner approval required")
        elif stage == "owner":
            require(event["proposal"] == self.proposal, "approval for another proposal")
            if self.mode == "existing_command":
                require(event["owner"] == "Karol Wojtaszek", "expected CRM process owner")
            self.owner_approved = outcome == "pass"
        elif stage == "scenarios":
            require(self.proposal and event["proposal"] == self.proposal, "stale proposal")
            require(self.owner_approved or not self.changes & OWNER, "missing owner approval")
            if self.mode == "existing_command":
                task_pairs(event)
            else:
                self.check_cases(event)
            self.revision, self.author = event["sha"], event["session"]
            if self.mode in PATCH_MODES:
                self.patch = event.get("patch")
                require(self.owner_approved and self.revision == self.base and filled(self.patch)
                        and re.fullmatch("[a-f0-9]{64}", self.patch), "invalid declaration checkpoint")
            else:
                require("patch" not in event and self.revision != self.base,
                        "contract change needs a new revision")
            self.validated = False
        elif stage == "validate":
            require(event["sha"] == self.revision, "checks for another contract revision")
            checks = event.get("checks")
            expected = CHECKS.keys()
            if self.patch:
                from declarations import CHECK_NAMES
                expected = CHECK_NAMES
                self.report = event["report"]
                if self.mode == "existing_command":
                    self.models = reviewed_models(event)
                require(event["patch"] == self.patch and re.fullmatch("[0-9a-f]{64}", self.report),
                        "stale validation patch or invalid report")
            require(isinstance(checks, dict) and checks.keys() == expected and
                    all(type(code) is int for code in checks.values()), "missing check exit codes")
            self.validated = outcome == "pass"
            require(not self.validated or not any(checks.values()), "failed contract checks")
        elif stage == "contract_review":
            require(self.validated and event["sha"] == self.revision, "unvalidated contract")
            require(event["session"] != self.author, "independent contract review required")
            if self.patch:
                require(event["patch"] == self.patch and event["report"] == self.report
                        and event["proposal"] == self.proposal, "stale declaration review")
                if self.mode == "existing_command":
                    require(reviewed_models(event) == self.models, "stale model review")
            self.approved = self.revision if outcome == "pass" else None
        elif stage == "build":
            require(self.approved and event.get("contractBase") == self.approved,
                    "build needs the approved contract revision")

    def check_cases(self, event):
        for key, expected in (("success", self.commands), ("rejected", self.invariants)):
            cases = event.get(key)
            require(isinstance(cases, dict) and expected <= cases.keys()
                    and all(map(filled, cases.values())), f"missing {key} scenarios")

    def assignment(self):
        require(self.approved, "contract checkpoint incomplete")
        return {"base": self.base, "contractBase": self.approved,
                **({"patch": self.patch} if self.patch else {})}


def run_checks():
    for args in CHECKS.values():
        subprocess.run(["mise", "exec", "--", "mix", *args], check=True, stdout=sys.stderr)


def authorize(result, repo="."):
    """Check the worker checkout immediately before handing it to the builder."""
    require(result["stage"] == "build", "implementation is not the next stage")
    base, revision = result["base"], result["contractBase"]

    def git(*args):
        return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()

    require(not git("rev-parse", "--show-prefix"), "run from the worker checkout root")
    require(not git("status", "--porcelain"), "builder needs a clean checkout")
    head = git("rev-parse", "HEAD")
    require(head == (result["candidate"] or revision), "wrong builder checkout revision")
    require(git("merge-base", base, revision) == base and
            git("merge-base", revision, head) == revision, "unrelated contract revision")
    if base != revision:
        files = git("diff", "--no-renames", "--name-only", base, revision).splitlines()
        contract_files(files)
    require(not git("diff", "--name-only", revision, head, "--", *CONTRACT_PATHS),
            "contract changed after review")


def is_contract(path):
    return path in CONTRACT_PATHS or path.startswith("lib/crm/contracts/")


def contract_files(files):
    require(any(is_contract(f) and f.endswith(".ex") for f in files), "no contract source changes")
    require(all(is_contract(f) or f.startswith("test/crm/contracts/") for f in files),
            "separate contract and implementation revisions")

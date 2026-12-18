"""Contract-first invariants for the issue workflow."""
import re
import subprocess
import sys

TASK_COMMANDS = {"create_task", "edit_task"}
TASK_RULE = "valid_task_deadline"
TASK_PROPOSAL = "GRO-80 v1 · 2026-12-17 · Task deadline kind"
V2 = "existing_command_v2"
PATCH_MODES = ("declaration", "existing_command", V2)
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


def exact(value, keys):
    require(isinstance(value, dict) and value.keys() == set(keys.split()), "unexpected declaration keys")


def identifier(value):
    return filled(value) and re.fullmatch("[a-z][a-z0-9_]*", value)


def reference(value, issue):
    return filled(value) and re.fullmatch(
        rf"https://linear\.app/empoweredhouse/issue/{issue}#comment-[0-9a-f]{{8}}(?:-[0-9a-f]{{4}}){{3}}-[0-9a-f]{{12}}", value)


def proposal_digest(spec, issue, milestone, base):
    from declarations import digest
    return digest([issue, milestone, base, spec])


def runtime_data(value, prior, *, identity=True, depth=0):
    require(depth <= 12, "nested runtime data")
    if isinstance(value, dict):
        if "$event" in value:
            exact(value, "$event")
            index = value["$event"]
            require(type(index) is int and 0 <= index < prior, "invalid event reference")
        elif "$identity" in value:
            exact(value, "$identity")
            require(identity and prior and identifier(value["$identity"]), "invalid identity reference")
        else:
            require(all(identifier(key) for key in value), "unexpected runtime key")
            for child in value.values():
                runtime_data(child, prior, identity=identity, depth=depth+1)
    elif isinstance(value, list):
        for child in value:
            runtime_data(child, prior, identity=identity, depth=depth+1)
    else:
        require(value is None or isinstance(value, (str, bool, int)), "unsupported runtime literal")


def validate_delta(spec, issue, changes):
    exact(spec, "stage outcome mode proposal reference revision replay commands invariants delta")
    require(spec["outcome"] == "pass" and reference(spec["reference"], issue)
            and type(spec["revision"]) is int and spec["revision"] > 0, "explicit owner approval required")
    delta = spec["delta"]
    exact(delta, "contract source aggregate command fields state rules examples history")
    source = delta["source"]
    require(re.fullmatch(r"crm\.[a-z][a-z0-9_]*", delta["contract"])
            and re.fullmatch(r"lib/crm/contracts/[a-z][a-z0-9_]*\.ex", source)
            and identifier(delta["aggregate"]) and identifier(delta["command"]), "invalid command scope")
    rules = delta["rules"]
    require(isinstance(rules, dict) and rules and rules.keys() == names(spec, "invariants")
            and all(identifier(k) and filled(v) for k, v in rules.items()), "invalid named rules")
    require(not spec["commands"] and changes == ({"invariant", "command_fields"} if delta["fields"]
            else {"invariant"}), "unexpected impact")
    for group in ("state", "fields"):
        fields = delta[group]
        require(isinstance(fields, dict) and all(identifier(k) and identifier(v)
                for k, v in fields.items()), "expected optional field types")
    examples = delta["examples"]
    require(isinstance(examples, list) and len(examples) == len(rules) + 1, "missing examples")
    titles, outcomes = set(), set()
    for example in examples:
        exact(example, "title given input expect rejected runtime")
        title, refusal = example["title"], example["rejected"]
        require(filled(title) and title not in titles and refusal not in outcomes
                and (refusal is None or refusal in rules), "ambiguous scenario")
        titles.add(title)
        outcomes.add(refusal)
        require(isinstance(example["input"], dict) and isinstance(example["expect"], list)
                and len(example["expect"]) == int(refusal is None), "invalid scenario expectation")
        for group in ("given", "expect"):
            require(isinstance(example[group], list), "expected scenario steps")
            for step in example[group]:
                exact(step, "event data")
                require(identifier(step["event"]) and isinstance(step["data"], dict), "invalid event")
        runtime = example["runtime"]
        exact(runtime, "setup input reads" + (" event payload changed" if refusal is None else ""))
        names(runtime, "reads")
        require(isinstance(runtime["setup"], list) and 1 <= len(runtime["setup"]) <= 16
                and isinstance(runtime["input"], dict), "invalid runtime example")
        runtime_data(runtime["input"], len(runtime["setup"]))
        for index, step in enumerate(runtime["setup"]):
            exact(step, "command input")
            require(identifier(step["command"]) and isinstance(step["input"], dict), "invalid setup")
            runtime_data(step["input"], index)
        if refusal is None:
            require(delta["fields"].keys() <= runtime["input"].keys(), "untested command fields")
            require(runtime["event"] == example["expect"][0]["event"]
                    and isinstance(runtime["payload"], dict) and runtime["payload"]
                    and isinstance(runtime["changed"], dict) and runtime["changed"] != runtime["input"],
                    "invalid success or changed intent")
            for key in ("payload", "changed"):
                runtime_data(runtime[key], len(runtime["setup"]))
            effect = runtime["event"]
    history = delta["history"]
    exact(history, "events state")
    require(isinstance(history["events"], list) and 2 <= len(history["events"]) <= 32
            and isinstance(history["state"], dict) and history["state"]
            and delta["state"].keys() <= history["state"].keys(), "missing replay coverage")
    for step in history["events"]:
        exact(step, "event data")
        require(identifier(step["event"]) and isinstance(step["data"], dict), "invalid replay step")
        runtime_data(step["data"], 0)
    require(any(step["event"] == effect for step in history["events"]), "missing historical effect")
    runtime_data(history["state"], len(history["events"]), identity=False)


def mappings(delta):
    cmd = delta["command"]
    examples = delta["examples"]
    return dict(success={cmd: next(e["title"] for e in examples if e["rejected"] is None)},
                rejected={cmd: {e["rejected"]: e["title"] for e in examples if e["rejected"]}})


class ContractGate:
    def __init__(self, issue=None, milestone=None):
        self.issue, self.milestone = issue, milestone
        self.mode = None
        self.base = self.approved = self.revision = self.proposal = None
        self.changes = set()
        self.patch = None
        self.owner_approved = self.validated = False

    def apply(self, event):
        stage, outcome = event["stage"], event["outcome"]
        if self.mode == V2 and stage in ("owner", "scenarios", "validate", "contract_review"):
            require(event.get("proposalDigest") == self.binding, "stale proposal evidence")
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
            if self.mode == V2:
                validate_delta(event, self.issue, self.changes)
                self.delta = event["delta"]
                self.binding = proposal_digest(event, self.issue, self.milestone, self.base)
                self.reference = event["reference"]
            elif self.mode == "existing_command":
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
            if self.mode == V2:
                exact(event, "stage outcome owner human proposal proposalDigest")
                require(event["owner"] == "Karol Wojtaszek" and reference(event["human"], self.issue)
                        and event["human"] != self.reference, "expected independent owner evidence")
            self.owner_approved = outcome == "pass"
        elif stage == "scenarios":
            require(self.proposal and event["proposal"] == self.proposal, "stale proposal")
            require(self.owner_approved or not self.changes & OWNER, "missing owner approval")
            if self.mode == "existing_command":
                task_pairs(event)
            elif self.mode == V2:
                exact(event, "stage outcome proposal proposalDigest sha patch session success rejected")
                require(all(event[k] == v for k, v in mappings(self.delta).items()), "wrong scenario mapping")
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
            if self.mode == V2:
                exact(event, "stage outcome sha proposalDigest report checks patch beforeModel afterModel difference")
            require(event["sha"] == self.revision, "checks for another contract revision")
            checks = event.get("checks")
            expected = CHECKS.keys()
            if self.patch:
                from declarations import CHECK_NAMES
                expected = CHECK_NAMES
                self.report = event["report"]
                if self.mode in ("existing_command", V2):
                    self.models = reviewed_models(event)
                    if self.mode == V2:
                        self.difference = event.get("difference", "")
                        require(re.fullmatch("[0-9a-f]{64}", self.difference), "invalid difference")
                require(event["patch"] == self.patch and re.fullmatch("[0-9a-f]{64}", self.report),
                        "stale validation patch or invalid report")
            require(isinstance(checks, dict) and checks.keys() == expected and
                    all(type(code) is int for code in checks.values()), "missing check exit codes")
            self.validated = outcome == "pass"
            require(not self.validated or not any(checks.values()), "failed contract checks")
        elif stage == "contract_review":
            if self.mode == V2:
                exact(event, "stage outcome sha proposal proposalDigest report patch beforeModel afterModel "
                      "difference session findings impactLog")
            require(self.validated and event["sha"] == self.revision, "unvalidated contract")
            require(event["session"] != self.author, "independent contract review required")
            if self.patch:
                require(event["patch"] == self.patch and event["report"] == self.report
                        and event["proposal"] == self.proposal, "stale declaration review")
                if self.mode in ("existing_command", V2):
                    require(reviewed_models(event) == self.models, "stale model review")
                    if self.mode == V2:
                        require(event.get("difference") == self.difference, "stale difference")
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
        return {**({"proposalDigest": self.binding} if self.mode == V2 else {}),
                "base": self.base, "contractBase": self.approved,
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

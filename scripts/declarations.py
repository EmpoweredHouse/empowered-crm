"""Opt-in, additive command declarations. All executable checks still run on the real app."""
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from contract_gate import CONTRACT_PATHS, require, run_checks

ROOT = Path(__file__).resolve().parent
CACHE = Path("_build/declarations")
LOCK = "ehos_contract.lock"
TESTS = "test/crm/contracts"
CAPABILITIES = f"{TESTS}/api_capabilities_test.exs"
CHECK_NAMES = {"compile", "contract", "schema", "coverage"}
PROTECTED = (*CONTRACT_PATHS, TESTS, "test/support/api_case.ex", "mix.exs", "mix.lock",
             ".tool-versions", "scripts", ".factory")


def digest(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def paths(files):
    require(isinstance(files, dict) and files, "empty declaration patch")
    for path, content in files.items():
        require(isinstance(content, str) and content, "expected complete file contents")
        if path == CAPABILITIES:
            continue  # Compared byte for byte with the generated extension before validation.
        test = re.fullmatch(r"test/crm/contracts/([a-z][a-z0-9_]*)_test\.exs", path)
        if test:
            name = "".join(word.capitalize() for word in test[1].split("_"))
            require(content == f"defmodule Crm.Contracts.{name}Test do\n"
                    f"  use EhosContract.ScenarioCase, contract: Crm.Contracts.{name}\nend\n"
                    and f"lib/crm/contracts/{test[1]}.ex" in files, "expected matching ScenarioCase")
        else:
            require(path in ("lib/crm/domain.ex", LOCK) or
                    re.fullmatch(r"lib/crm/contracts/[a-z][a-z0-9_]*\.ex", path),
                    "only declarations, schema lock and ScenarioCase wrappers allowed")


def coverage(before, after, spec, cases):
    require(Counter(before["facts"]) <= Counter(after["facts"]), "changed existing declaration")
    require(before["values"] == after["values"], "domain invariant change needs separate review")
    for kind, mapping in (("commands", "success"), ("invariants", "rejected")):
        old, new = (set(map(tuple, m[kind])) for m in (before, after))
        require(old <= new, "changed or removed existing " + kind)
        added = new - old
        names = {row[2] for row in added}
        require(len(names) == len(added) and names == set(spec[kind]) == cases[mapping].keys(),
                "unexpected compiled " + kind)
        for contract, unit, name, _ in added:
            matches = [(cmd, rejection, emits) for c, u, cmd, title, rejection, emits
                       in after["scenarios"] if (c, u, title) == (contract, unit, cases[mapping][name])]
            require(len(matches) == 1, "missing or ambiguous scenario for " + name)
            cmd, rejection, emits = matches[0]
            require((cmd == name and rejection is None and emits) if kind == "commands"
                    else rejection == name and cmd in spec["commands"], "wrong scenario for " + name)


def mix(cwd, *args, env=None):
    subprocess.run(["mise", "exec", "--", "mix", *args], cwd=cwd, env=env,
                   stdout=sys.stderr, check=True)


def link_dependencies(root, environment):
    relative = Path("_build") / environment / "lib"
    lib = root / relative
    lib.mkdir(parents=True)
    for dep in relative.resolve().glob("*"):
        if dep.name != "crm":
            (lib / dep.name).symlink_to(dep)


def isolated(base, files, spec, cases, previous=None):
    """Compile the assessed sources and overlay without loading CRM implementation beams."""
    CACHE.mkdir(parents=True, exist_ok=True)
    for name in files:
        if name.startswith("lib/crm/contracts/"):
            test = f"{TESTS}/{Path(name).stem}_test.exs"
            if not git("ls-tree", base, "--", name):
                require(test in files, "new contract requires a ScenarioCase wrapper")
        if name != CAPABILITIES and name.startswith(TESTS + "/"):
            require(not git("ls-tree", base, "--", name), "cannot replace existing tests")
    deps = Path(os.environ.get("MIX_DEPS_PATH", "deps")).resolve()
    env = dict(os.environ, MIX_ENV="dev", MIX_DEPS_PATH=str(deps))
    for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT", "MIX_EXS", "ERL_LIBS"):
        env.pop(key, None)
    with tempfile.TemporaryDirectory(dir=CACHE) as folder:
        root = Path(folder)
        sources = subprocess.check_output(["git", "archive", base, "mix.exs", "mix.lock",
                                           "config", *CONTRACT_PATHS])
        subprocess.run(["tar", "-xf", "-", "-C", root], input=sources, check=True)
        link_dependencies(root, "dev")

        def run(*args):
            mix(root, *args, env=env)

        def model():
            run("compile", "--warnings-as-errors")
            run("ehos_contract.check")
            run("run", "--no-start", ROOT / "declaration_model.exs", "export")
            return json.loads((root / "model.json").read_text())

        before = model()
        require(previous is None or digest(before) == previous, "compiled declaration base drift")
        run("ehos_contract.schema", "--check")
        sources = [path for path in files if path.endswith(".ex")]
        require(sources, "missing declaration source")
        for path in sources:
            target = root / "patch" / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(files[path].encode())
        run("run", "--no-start", ROOT / "declaration_model.exs", "guard",
            *["patch/" + p for p in sources])
        for path in sources:
            (root / "patch" / path).replace(root / path)
        after = model()
        original = (root / LOCK).read_bytes()
        run("ehos_contract.schema")
        require((root / LOCK).read_bytes() == (files[LOCK].encode() if LOCK in files else original),
                "schema lock differs from the compatible extension of the assessed lock")
        run("ehos_contract.schema", "--check")
        coverage(before, after, spec, cases)
        return digest(after)


def checkpoint(history):
    events = history["events"]
    index = max(i for i, e in enumerate(events) if e["stage"] == "scenarios")
    cases = events[index]
    spec = events[index - 2]
    require(spec["stage"] == "specify" and events[index - 1]["stage"] == "owner"
            and spec["commands"], "new commands need owner approval")
    return spec, cases, {**history, "events": events[:index + 1]}


def capabilities(base, spec):
    source = subprocess.check_output(["git", "show", f"{base}:{CAPABILITIES}"], text=True)
    marker = "      Map.new([\n"
    require(source.count(marker) == 1, "capability test layout changed")
    entries = ""
    for name in sorted(spec["commands"]):
        require(re.fullmatch("[a-z][a-z0-9_]*", name), "invalid command name")
        entries += f'        entry("crm.{name}", :command, %{{}}),\n'
    return source.replace(marker, marker + entries)


def package(history, filename):
    spec, owner = history["events"][-2:]
    require(spec.get("mode") == "declaration" and spec["commands"] and owner["stage"] == "owner"
            and owner["outcome"] == "pass", "approved new commands required")
    base = next(e["base"] for e in history["events"] if e["stage"] == "impact")
    clean(base)
    files = json.loads(Path(filename).read_text())
    paths(files)
    require(CAPABILITIES not in files, "capability cases are generated")
    files[CAPABILITIES] = capabilities(base, spec)
    key = digest(files)
    CACHE.mkdir(parents=True, exist_ok=True)
    (CACHE / (key + ".json")).write_text(json.dumps(files, indent=2))
    return {"patch": key, "sha": base}


def patch(cases):
    key = cases["patch"]
    require(re.fullmatch("[a-f0-9]{64}", key), "invalid patch digest")
    files = json.loads((CACHE / (key + ".json")).read_text())
    require(digest(files) == key, "patch digest mismatch")
    paths(files)
    return files


def clean(head):
    require(not git("rev-parse", "--show-prefix") and git("rev-parse", "HEAD") == head
            and not git("status", "--porcelain", "--untracked-files=all"), "wrong or dirty checkout")


def declaration(history, retry=None):
    spec, cases, prefix = checkpoint(history)
    base = cases["sha"]
    clean(retry or base)
    files = patch(cases)
    require(files.get(CAPABILITIES) == capabilities(base, spec), "unreviewable capability changes")
    if retry:
        compare(base, retry, files)
    run_checks()
    model = isolated(base, files, spec, cases)
    clean(retry or base)
    return {"report": digest([prefix, model]), "patch": cases["patch"], "sha": base,
            "checks": dict.fromkeys(sorted(CHECK_NAMES), 0)}


def compare(base, tree, files):
    require(git("merge-base", base, "HEAD") == base, "unrelated declaration base")
    changed = git("diff", "--no-renames", "--name-only", base, tree, "--", *PROTECTED).splitlines()
    require(set(changed) == files.keys(), "reviewed declaration paths changed")
    for path, content in files.items():
        blob = subprocess.check_output(["git", "hash-object", "--stdin"], input=content.encode())
        require(git("ls-tree", tree, "--", path) == f"100644 blob {blob.decode().strip()}\t{path}",
                "reviewed declaration content changed")


def ticket(history, kind):
    return CACHE / (digest(history) + "." + kind)


def authorize_patch(history, result):
    retry = result["candidate"]
    proof = declaration(history, retry)
    review = next(e for e in reversed(history["events"]) if e["stage"] == "contract_review")
    require(proof["report"] == review["report"], "declaration report drift")
    if retry:
        verify_build(history, retry)
    ticket(history, "authorized").write_text(retry or result["base"])


def apply_patch(history, result):
    base = result["base"]
    require(not result["candidate"] and ticket(history, "authorized").read_text() == base,
            "apply requires fresh first authorization")
    clean(base)
    files = patch(checkpoint(history)[1])
    for name in files:
        path = Path(name)
        require(path.resolve() == Path.cwd() / path and
                (not path.exists() or git("ls-files", "--", name) == name), "unsafe destination")
    for name, content in files.items():
        Path(name).write_bytes(content.encode())


def verified_precommit():
    """Run the mutating alias on a disposable copy of the clean commit."""
    with tempfile.TemporaryDirectory(dir=CACHE) as folder:
        root = Path(folder).resolve()
        archive = subprocess.check_output(["git", "archive", "HEAD"])
        subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
        deps = Path(os.environ.get("MIX_DEPS_PATH", "deps")).resolve()
        (root / "deps").symlink_to(deps)
        link_dependencies(root, "test")
        env = dict(os.environ, MIX_DEPS_PATH=str(deps))
        for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
            env.pop(key, None)
        names = git("ls-files", "-z").split("\0")[:-1]
        originals = {name: (root / name).read_bytes() for name in names}
        mix(root, "precommit", env=env)
        for name, original in originals.items():
            require((root / name).read_bytes() == original, "precommit changed " + name)


def executable(histories, *, committed=False):
    CACHE.mkdir(parents=True, exist_ok=True)
    if committed:
        verified_precommit()
    else:
        mix(".", "precommit")
    run_checks()
    with tempfile.TemporaryDirectory(dir=CACHE) as folder:
        model = Path(folder).resolve() / "candidate.json"
        mix(".", "run", "--no-start", ROOT / "declaration_model.exs", "candidate", model)
        history = histories[-1]
        prefix = checkpoint(history)[2]
        review = next(e for e in reversed(history["events"]) if e["stage"] == "contract_review")
        compiled = json.loads(model.read_text())
        require(digest([prefix, digest(compiled)]) == review["report"],
                "compiled candidate differs from the reviewed declaration")
        for record in histories:
            check_requests(record, compiled, Path(folder).resolve())


def check_requests(record, compiled, folder):
    spec, cases, _ = checkpoint(record)
    refusals = {}
    for invariant, title in cases["rejected"].items():
        commands = [cmd for _, _, cmd, description, rejected, _ in compiled["scenarios"]
                    if (description, rejected) == (title, invariant) and cmd in spec["commands"]]
        require(len(commands) == 1, "ambiguous invariant refusal " + invariant)
        refusals.setdefault(commands[0], []).append(invariant)
    receipt = folder / digest(record)
    mix(".", "test", "scripts/declaration_api_test.exs", "--warnings-as-errors",
        env=dict(os.environ, DECLARATION_COMMANDS=json.dumps(spec["commands"]),
                 DECLARATION_REFUSALS=json.dumps(refusals),
                 DECLARATION_RECEIPT=str(receipt)))
    require(receipt.is_file(), "credentialed tests did not finish")


def staged():
    require(not git("diff", "--name-only") and
            not git("ls-files", "--others", "--exclude-standard"), "stage the exact candidate")
    return git("write-tree")


def seal(history, result):
    _, cases, _ = checkpoint(history)
    parent = result["candidate"] or result["base"]
    require(git("rev-parse", "HEAD") == parent and
            ticket(history, "authorized").read_text() == parent, "fresh authorization required")
    tree = staged()
    compare(result["base"], tree, patch(cases))
    executable([history])
    require(staged() == tree and git("rev-parse", "HEAD") == parent, "candidate changed during checks")
    ticket(history, "checked").write_text(tree)
    return tree


def verify_build(history, candidate):
    events = history["events"]
    index = max(i for i, e in enumerate(events) if e["stage"] == "build")
    prior = {**history, "events": events[:index]}
    _, cases, _ = checkpoint(prior)
    parent = next((e["sha"] for e in reversed(prior["events"]) if e["stage"] == "build"),
                  cases["sha"])
    clean(candidate)
    require(events[index]["sha"] == candidate and git("show", "-s", "--format=%P", candidate) == parent
            and ticket(prior, "authorized").read_text() == parent
            and ticket(prior, "checked").read_text() == git("rev-parse", candidate + "^{tree}"),
            "candidate lacks authorized precommit checks")
    compare(cases["sha"], candidate, patch(cases))
    executable([prior], committed=True)
    clean(candidate)


def opted_in(history):
    return history["flow"] == "issue" and next(
        (e.get("mode") for e in reversed(history["events"]) if e["stage"] == "specify"),
        None) == "declaration"


def review_chain(records, head):
    # Every declaration extends the same generated inventory. Order by ancestry,
    # independent of the order of the issue cards in the milestone.
    ordered = sorted(records, key=lambda r: int(git("rev-list", "--count", r["events"][-1]["sha"])))
    following = head
    for record in reversed(ordered):
        candidate = record["events"][-1]["sha"]
        require(git("merge-base", candidate, following) == candidate and
                not git("diff", "--name-only", candidate, following, "--", *PROTECTED,
                        "test/support/declaration_fixtures.ex"),
                "unreviewed declaration changes between approved builds")
        following = checkpoint(record)[1]["sha"]
    return ordered


def reviewed(record, previous):
    candidate = record["events"][-1]["sha"]
    spec, cases, _ = checkpoint(record)
    files = patch(cases)
    require(files.get(CAPABILITIES) == capabilities(cases["sha"], spec), "capability test drift")
    parent = cases["sha"]
    for event in record["events"]:
        if event["stage"] == "build":
            require(git("show", "-s", "--format=%P", event["sha"]) == parent,
                    "integration lost authorized build ancestry")
            compare(cases["sha"], event["sha"], files)
            parent = event["sha"]
    require(parent == candidate, "unreviewed integration candidate")
    model = isolated(cases["sha"], files, spec, cases, previous)
    review = next(e for e in reversed(record["events"]) if e["stage"] == "contract_review")
    require(digest([checkpoint(record)[2], model]) == review["report"], "integration report drift")
    return model


def integrated(records, head):
    if not records:
        return
    clean(head)
    ordered = review_chain(records, head)
    previous = None
    for record in ordered:
        previous = reviewed(record, previous)
    # The final report covers the complete cumulative model, including the domain.
    executable(ordered, committed=True)
    clean(head)

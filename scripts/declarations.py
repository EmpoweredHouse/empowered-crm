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

from contract_gate import (V2, CONTRACT_PATHS, PATCH_MODES, TASK_RULE, contract_files, filled, query_inputs,
                           require, reviewed_models, run_checks, task_pairs)

ROOT = Path(__file__).resolve().parent
CACHE = Path("_build/declarations")
LOCK = "ehos_contract.lock"
TASKS = "lib/crm/contracts/tasks.ex"
TESTS = "test/crm/contracts"
CAPABILITIES = f"{TESTS}/api_capabilities_test.exs"
CHECK_NAMES = {"compile", "contract", "schema", "coverage"}
ROUTER = "lib/crm_web/router.ex"
API = "test/support/api_case.ex"
FIXTURE = "test/support/declaration_fixtures.ex"
PROTECTED = (*CONTRACT_PATHS, TESTS, API, ROUTER, "test/support/conn_case.ex",
             "test/support/data_case.ex", "test/test_helper.exs", "config/test.exs", "mix.exs", "mix.lock",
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


def model_digest(model):
    # Query definitions are already bound by facts and compiled module hashes.
    return digest({key: value for key, value in model.items() if key not in ("queries", "taskReview", "aggregateReview")})


def existing(spec):
    return spec.get("mode") == "existing_command"


def aggregate(spec):
    return spec.get("mode") == V2


def retain_delta(retained, before, after, replacements):
    scopes = {scope for scope, _, _ in replacements}
    removed = Counter(old for _, old, _ in replacements)
    added = Counter(new for _, _, new in replacements)
    require(len(scopes) == len(removed) == len(added) == len(replacements)
            and retained <= before and before - after == removed and added <= after - before
            and all(before[key] == 1 for key in removed) and all(after[key] == 1 for key in added),
            "unproved or overlapping identity replacement")
    retained.subtract(retained & removed)
    retained.update(after - before)
    require(retained <= after, "lost retained declaration")


def replacements(before, after, delta):
    scope = [delta[k] for k in ("contract", "aggregate", "command")]
    old, new = (m["aggregateReview"] for m in (before, after))
    require(old["scope"] == new["scope"] == scope and old["frozen"] == new["frozen"]
            and old["delta"] == new["delta"], "changed frozen aggregate declarations")
    changes = []
    for model in (before, after):
        rows = [r for r in model["commands"] if r[:3] == scope]
        require(len(rows) == 1 and sum(r[2] == scope[2] for r in model["commands"]) == 1
                and scope[2] not in dict(model["queries"]), "ambiguous command")
        changes.append(digest(rows[0]))
    result = [["command", old["command"], new["command"]], ["row", *changes]]
    if delta["state"]:
        result.append(["unit", old["unit"], new["unit"]])
    else:
        require(old["unit"] == new["unit"], "unexpected unit replacement")
    return result


def coverage(before, after, spec, cases):
    if existing(spec):
        old, new = before["taskReview"], after["taskReview"]
        require(old["frozen"] == new["frozen"] and not old["additions"],
                "changed existing task declarations or grants")
        require(Counter(map(digest, new["additions"])) == Counter(map(digest, task_pairs(cases))),
                "missing or ambiguous task command examples")
        return
    require(Counter(before["facts"]) <= Counter(after["facts"]), "changed existing declaration")
    require(before["values"] == after["values"], "domain invariant change needs separate review")
    inputs = query_inputs(spec)
    old = {name: params for name, params in before.get("queries", [])}
    new = {name: params for name, params in after.get("queries", [])}
    require(old.items() <= new.items(), "changed existing queries")
    require({name: new[name] for name in new.keys() - old.keys()} ==
            {name: sorted(params) for name, params in inputs.items()}, "unexpected compiled queries or inputs")
    for model in (before, after):
        names = [row[2] for row in model["commands"]] + [row[0] for row in model.get("queries", [])]
        require(len(names) == len(set(names)), "duplicate compiled capability")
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


def link_dependencies(root, environment, source=Path(".")):
    relative = Path("_build") / environment / "lib"
    lib = root / relative
    lib.mkdir(parents=True)
    for dep in (source / relative).resolve().glob("*"):
        if dep.name != "crm":
            (lib / dep.name).symlink_to(dep)


def check_dependencies(deps, lib, live_view, postgrex):
    require(all(p.is_dir() and p.resolve() == p and not any(child.is_symlink() for child in p.iterdir())
                for p in (deps, lib)), "missing or linked dependency tree")
    for package, version in (("phoenix_live_view", live_view), ("postgrex", postgrex)):
        source = deps / package / "mix.exs"
        app = lib / package / "ebin" / (package + ".app")
        require(all(p.is_file() and p.resolve() == p and p.stat().st_nlink == 1 for p in (source, app))
                and re.findall(r'^\s*@version\s+"([^"]+)"', source.read_text(), re.M) == [version]
                and app.read_text().startswith("{application," + package + ",")
                and re.findall(r'{vsn,"([^"]+)"}', app.read_text()) == [version],
                f"missing or mismatched {package} sources or dev build")


def historical_root(current, issue="GRO-274"):
    root = Path(os.environ.get(issue.replace("-", "_") + "_HISTORICAL_ROOT", ""))
    deps = root / "deps"
    lib = root / "_build/dev/lib"
    lock = root / "mix.lock"
    pins, version = {"GRO-274": (DEPENDENCY_BLOBS, "1.2.16"),
                     "GRO-275": (POSTGREX_BLOBS, "1.2.17")}[issue]
    require(root.is_absolute() and root.resolve() == root and root != Path.cwd()
            and lock.is_file() and lock.resolve() == lock and lock.stat().st_nlink == 1
            and git("hash-object", str(lock)) == pins["mix.lock"][0]
            and all(not a.is_relative_to(b) and not b.is_relative_to(a)
                    for a in (deps, lib) for b in (current, (Path.cwd() / "_build/dev/lib").resolve())),
            f"missing or mismatched private {issue} historical dependencies")
    check_dependencies(deps, lib, version, "0.22.4")
    return root


def isolated(base, files=None, spec=None, cases=None, previous=None, retained=None, *, historical=None):
    """Compile the assessed sources and overlay without loading CRM implementation beams."""
    CACHE.mkdir(parents=True, exist_ok=True)
    for name in files or {}:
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
        source = Path(".")
        if historical is not None:
            pin = git("hash-object", str(historical / "mix.lock"))
            end = {DEPENDENCY_BLOBS["mix.lock"][0]: DEPENDENCY_BASE,
                   POSTGREX_BLOBS["mix.lock"][0]: POSTGREX_BASE}.get(pin)
            require(end and git("merge-base", base, end) == base
                    and git("hash-object", str(root / "mix.lock")) == pin, "wrong historical revision or lock")
            source = historical
            env["MIX_DEPS_PATH"] = str(source / "deps")
        elif retained is not None:
            require((root / "mix.lock").read_bytes() == Path("mix.lock").read_bytes(), "wrong current archive lock")
        link_dependencies(root, "dev", source)

        def run(*args):
            mix(root, *args, env=env)

        def model(*inputs):
            run("compile", "--warnings-as-errors")
            run("ehos_contract.check")
            run("run", "--no-start", ROOT / "declaration_model.exs", "export", *inputs)
            return json.loads((root / "model.json").read_text())

        tasks = spec is not None and existing(spec)
        scoped = spec is not None and aggregate(spec)
        if scoped:
            check_inventory(base, files, spec)
            (root / "delta.json").write_text(json.dumps(spec["delta"]))
            before = model("aggregate", "before", "delta.json")
        else:
            before = model("{}", "before") if tasks else model()
        require(previous is None or model_digest(before) == previous, "compiled declaration base drift")
        run("ehos_contract.schema", "--check")
        if files is None:
            require(retained <= identities(before), "normal revision changed a reviewed addition")
            return model_digest(before)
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
        if scoped:
            # Remove the entire CRM build so the overlay cannot reuse the base's beams.
            import shutil
            shutil.rmtree(root / "_build/dev/lib/crm")
            after = model("aggregate", "after", "delta.json")
        else:
            after = model("{}", "after") if tasks else model(json.dumps(query_inputs(spec)))
        original = (root / LOCK).read_bytes()
        run("ehos_contract.schema")
        require((root / LOCK).read_bytes() == (files[LOCK].encode() if LOCK in files else original),
                "schema lock differs from the compatible extension of the assessed lock")
        run("ehos_contract.schema", "--check")
        if scoped:
            changes = replacements(before, after, spec["delta"])
            retain_delta(Counter() if retained is None else retained, identities(before), identities(after), changes)
            return dict(beforeModel=model_digest(before), afterModel=model_digest(after),
                        difference=digest([before["aggregateReview"], after["aggregateReview"], changes]))
        coverage(before, after, spec, cases)
        if retained is not None:
            require(retained <= identities(after), "changed a reviewed addition")
            retained.update(identities(after) - identities(before))
        if tasks:
            return dict(beforeModel=model_digest(before), afterModel=model_digest(after))
        return model_digest(after)


def identities(model):
    return Counter(model["facts"] + [digest(row) for row in model["invariants"] + model["commands"]])


def checkpoint(history):
    events = history["events"]
    index = max(i for i, e in enumerate(events) if e["stage"] == "scenarios")
    cases = events[index]
    spec = events[index - 2]
    require(spec["stage"] == "specify" and events[index - 1]["stage"] == "owner"
            and (spec["commands"] or existing(spec) or aggregate(spec)), "commands need owner approval")
    return spec, cases, {**history, "events": events[:index + 1]}


def capabilities(base, spec):
    source = subprocess.check_output(["git", "show", f"{base}:{CAPABILITIES}"], text=True)
    marker = "      Map.new([\n"
    require(source.count(marker) == 1, "capability test layout changed")
    entries = ""
    for name in sorted(spec["commands"]):
        require(re.fullmatch("[a-z][a-z0-9_]*", name), "invalid command name")
        entries += f'        entry("crm.{name}", :command, %{{}}),\n'
    for name, params in query_inputs(spec).items():
        fields = [f'{key}: "{value}"' for key, value in sorted(params.items())]
        prefix = f'        entry("crm.{name}", :query, %{{'
        line = prefix + ", ".join(fields) + "}),"
        if fields and len(line) > 99:
            line = prefix + "\n          " + ",\n          ".join(fields) + "\n        }),"
        entries += line + "\n"
    for name in spec["commands"] + spec.get("queries", []):
        require(f'"crm.{name}"' not in source, "existing capability collision")
    return source.replace(marker, marker + entries)


def registrations(base, files):
    modules = []
    for path in sorted(files):
        if path.startswith("lib/crm/contracts/") and not git("ls-tree", base, "--", path):
            name = "".join(word.capitalize() for word in Path(path).stem.split("_"))
            modules.append("Crm.Contracts." + name)
    result = {}
    if modules:
        for path, marker, indent in [(API, "  @contracts [\n", "    "),
                                     (ROUTER, "      contracts: [\n", "        ")]:
            source = subprocess.check_output(["git", "show", f"{base}:{path}"]).decode()
            require(source.count(marker) == 1, "contract registration layout changed")
            entries = "".join(f"{indent}{module},\n" for module in modules)
            result[path] = source.replace(marker, marker + entries)
    return result


def check_inventory(base, files, spec):
    if aggregate(spec):
        path = spec["delta"]["source"]
        require(files.keys() == {path} and git("ls-tree", base, "--", path).startswith("100644 blob "),
                "only the existing contract source is allowed")
    elif existing(spec):
        require(files.keys() == {TASKS, LOCK} and git("ls-tree", base, "--", TASKS),
                "only the task contract and compatible schema lock are allowed")
    else:
        require(files.get(CAPABILITIES) == capabilities(base, spec), "unreviewable capability changes")


def package(history, filename):
    spec, owner = history["events"][-2:]
    require(spec.get("mode") in PATCH_MODES and owner["stage"] == "owner"
            and owner["outcome"] == "pass", "approved commands required")
    base = next(e["base"] for e in history["events"] if e["stage"] == "impact")
    clean(base)
    files = json.loads(Path(filename).read_text(), object_pairs_hook=unique_keys)
    paths(files)
    require(CAPABILITIES not in files, "capability cases are generated")
    if existing(spec) or aggregate(spec):
        check_inventory(base, files, spec)
    else:
        files[CAPABILITIES] = capabilities(base, spec)
    key = digest(files)
    CACHE.mkdir(parents=True, exist_ok=True)
    (CACHE / (key + ".json")).write_text(json.dumps(files, indent=2))
    return {"patch": key, "sha": base, "registration": registrations(base, files)}


def patch(cases):
    key = cases["patch"]
    require(re.fullmatch("[a-f0-9]{64}", key), "invalid patch digest")
    files = json.loads((CACHE / (key + ".json")).read_text(), object_pairs_hook=unique_keys)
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
    check_inventory(base, files, spec)
    if retry:
        compare(base, retry, files)
    run_checks()
    model = isolated(base, files, spec, cases)
    clean(retry or base)
    return {"report": report_digest(prefix, model), "patch": cases["patch"], "sha": base,
            **(model if existing(spec) or aggregate(spec) else {}),
            **({"proposalDigest": cases["proposalDigest"]} if aggregate(spec) else {}),
            "checks": dict.fromkeys(sorted(CHECK_NAMES), 0)}


def compare(base, tree, files):
    require(git("merge-base", base, "HEAD") == base, "unrelated declaration base")
    if len(files) == 1 and next(iter(files)).startswith("lib/crm/contracts/"):
        require(not git("diff", "--name-only", base, tree, "--", FIXTURE), "unexpected fixture change")
    files = {**files, **registrations(base, files)}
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
    if "beforeModel" in proof or "beforeModel" in review:
        require(reviewed_models(proof) == reviewed_models(review), "reviewed model drift")
    if aggregate(specification(history)):
        require(proof["difference"] == review["difference"], "stale compiled difference")
        ticket(history, "checked").unlink(missing_ok=True)
    if retry:
        verify_build(history, retry)
    ticket(history, "authorized").write_text(retry or result["base"])


def apply_patch(history, result):
    base = result["base"]
    require(not result["candidate"] and ticket(history, "authorized").read_text() == base,
            "apply requires fresh first authorization")
    clean(base)
    files = patch(checkpoint(history)[1])
    files.update(registrations(base, files))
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


def executable(histories, *, committed=False, expected=None):
    CACHE.mkdir(parents=True, exist_ok=True)
    if committed:
        verified_precommit()
    else:
        mix(".", "precommit")
    run_checks()
    with tempfile.TemporaryDirectory(dir=CACHE) as folder:
        model = Path(folder).resolve() / "candidate.json"
        mix(".", "run", "--no-start", ROOT / "declaration_model.exs", "candidate", model)
        compiled = json.loads(model.read_text())
        if expected is None:
            verify_report(histories[-1], model_digest(compiled))
        else:
            require(model_digest(compiled) == expected, "compiled candidate differs from reviewed revisions")
        for record in histories:
            check_requests(record, compiled, Path(folder).resolve())


def check_requests(record, compiled, folder):
    spec, cases, _ = checkpoint(record)
    if aggregate(spec):
        delta = spec["delta"]
        expected = [["history", delta["contract"], delta["command"]]]
        for example in delta["examples"]:
            rule = example["rejected"]
            row = [delta["contract"], delta["aggregate"], delta["command"], example["title"], rule, rule is None]
            require(compiled["scenarios"].count(row) == 1, "aggregate scenario drift")
            expected.append(["aggregate", delta["contract"], delta["command"], example["title"], rule])
        credentialed(folder, [], {}, {}, expected, False, delta)
        return
    commands = spec["changedCommands"] if existing(spec) else spec["commands"]
    if existing(spec):
        for cmd, title, rule, emits in task_pairs(cases):
            row = ["crm.tasks", "task", cmd, title, rule, emits]
            require(compiled["scenarios"].count(row) == 1, "task scenario drift")
        refusals = {name: [TASK_RULE] for name in commands}
    else:
        refusals = new_refusals(spec, cases, compiled)
    queries = query_inputs(spec)
    compiled_inputs = dict(compiled.get("queries", []))
    require(all(compiled_inputs.get(name) == sorted(params) for name, params in queries.items()),
            "candidate query input drift")
    expected = [["success", commands, sorted(queries)]]
    if existing(spec):
        expected.append(["history", "crm.tasks"])
    expected.extend([name, rule] for name, rules in refusals.items() for rule in rules)
    credentialed(folder, commands, queries, refusals, expected, existing(spec))


def credentialed(folder, commands, queries, refusals, expected, tasks, delta=None):
    with tempfile.TemporaryDirectory(dir=folder) as attempt:
        receipt = Path(attempt).resolve() / "cases"
        mix(".", "test", "scripts/declaration_api_test.exs", "--warnings-as-errors",
            env=dict(os.environ, DECLARATION_COMMANDS=json.dumps(commands),
                     DECLARATION_TASKS=json.dumps(tasks),
                     DECLARATION_AGGREGATE=json.dumps(delta),
                     DECLARATION_QUERIES=json.dumps(queries),
                     DECLARATION_REFUSALS=json.dumps(refusals),
                     DECLARATION_RECEIPT=str(receipt)))
        require(receipt.is_file(), "credentialed tests did not finish")
        actual = [json.loads(line) for line in receipt.read_text().splitlines()]
        require(Counter(map(digest, actual)) == Counter(map(digest, expected)), "missing or duplicate credentialed case")


def new_refusals(spec, cases, compiled):
    refusals = {}
    for invariant, title in cases["rejected"].items():
        commands = [cmd for _, _, cmd, description, rejected, _ in compiled["scenarios"]
                    if (description, rejected) == (title, invariant) and cmd in spec["commands"]]
        require(len(commands) == 1, "ambiguous invariant refusal " + invariant)
        refusals.setdefault(commands[0], []).append(invariant)
    return refusals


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
    files = patch(cases)
    if aggregate(specification(history)):
        require(not ticket(history, "checked").exists(), "already sealed")
    compare(result["base"], tree, files)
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


def specification(history):
    return next((e for e in reversed(history["events"]) if e["stage"] == "specify"), {})


def opted_in(history):
    return history["flow"] == "issue" and specification(history).get("mode") in PATCH_MODES


def assessment(record):
    return next(e["base"] for e in record["events"] if e["stage"] == "impact")


def review_chain(records, head):
    # The factory already replayed the full issue histories. Check the Git evidence too.
    ordered = sorted(records, key=lambda r: int(git("rev-list", "--count", r["events"][-1]["sha"])))
    following = head
    for record in reversed(ordered):
        candidate = record["events"][-1]["sha"]
        require(git("merge-base", candidate, following) == candidate and
                not git("diff", "--name-only", candidate, following, "--", *PROTECTED, FIXTURE),
                "unreviewed declaration changes between approved builds")
        following = assessment(record)
    return ordered


def protected_diff(revision, candidate):
    raw = git("diff", "--raw", "--no-abbrev", "--no-renames", revision, candidate, "--", *PROTECTED, FIXTURE)
    return digest([revision, candidate, raw]) if raw else None


def page_additions(before, after):
    marker = "    live_session :crm, on_mount: CrmWeb.Live.SignedIn do\n"
    require(before.count(marker) == 1, "unexpected CRM session layout")
    prefix, routes = before.split(marker)
    existing, end, suffix = routes.partition("    end\n")
    require(end and after.startswith(prefix + marker) and after.endswith(end + suffix),
            "only signed-in page additions allowed")
    remaining = iter(existing.splitlines(keepends=True))
    expected = next(remaining, None)
    for line in after[len(prefix + marker):-len(end + suffix)].splitlines(keepends=True):
        if line == expected:
            expected = next(remaining, None)
        else:
            require(re.fullmatch(r'      live "/[a-zA-Z0-9_:/-]+", [A-Z][a-zA-Z0-9.]*Live(?:, :[a-z_]+)?\n', line),
                    "only signed-in page additions allowed")
    require(expected is None, "existing page changed")


def implementation_changes(revision, candidate, registration):
    paths = set(git("diff", "--no-renames", "--name-only", revision, candidate,
                    "--", *PROTECTED, FIXTURE).splitlines())
    require(registration.keys() <= paths <= registration.keys() | {ROUTER},
            "unreviewed protected implementation paths")
    for path in paths:
        require(git("ls-tree", candidate, "--", path).startswith("100644 blob "), "invalid implementation file")
        actual = subprocess.check_output(["git", "show", f"{candidate}:{path}"]).decode()
        expected = registration.get(path)
        if path == ROUTER and actual != expected:
            original = expected or subprocess.check_output(["git", "show", f"{revision}:{path}"]).decode()
            page_additions(original, actual)
        else:
            require(actual == expected, "registration drift")


TOOLING_BASE = "f2ee9cc3c5a9f6885104e12d49703123f4f145da"
TOOLING_CHECKS = {"trustedNext", "unittest", "proof", "precommit", "fixtures"}
TOOLING = {
    ".agents/skills/dispatch-milestone/SKILL.md": "M",
    ".agents/skills/dispatch-milestone/commands.md": "A",
    ".claude/skills/dispatch-milestone/SKILL.md": "M",
    "docs/milestone-dispatch.md": "M",
    "docs/milestone-dispatch/declarations.md": "M",
    "scripts/declaration_api_test.exs": "M",
    "scripts/declarations.py": "M",
    "scripts/dispatchctl.py": "A",
    "scripts/factory.py": "M",
    "scripts/prove_declaration.py": "M",
    "scripts/test_declarations.py": "M",
    "scripts/test_dispatchctl.py": "A",
}


SIGNED_BASE = "154a5463aecb8376f00c2b63604c32a29de3d376"
SIGNED_TREE = "58693f1f1f78e0ab434b8ae40f74e276f72d9e9d"
SIGNED_TOOLING = dict.fromkeys((
    "scripts/declaration_model.exs", "scripts/declarations.py", "scripts/prove_declaration.py",
    "scripts/test_declarations.py", "docs/milestone-dispatch/declarations.md",
), "M")
DEPENDENCY_BASE = "4bcde3862f5db044aaaf6b3f35498593783ff83e"
DEPENDENCY_TREE = "fe2257e4f4231f97ba12489ba26f6782fe2fb5d0"
LAYOUT = "lib/crm_web/components/layouts.ex"
DEPENDENCY_BLOBS = {
    "mix.lock": ("25645162acbacc8beace2a888abc16a92fdbd7d5", "f710737b7f5637234131d7bc250238dec0f2cafe"),
    "scripts/prove_declaration.py": ("91d5f2300603e1b83a5d8f422a43b93f57917980",
                                     "41d2a8c43e8a4f14edccb8306453ee2c966e01dd"),
    LAYOUT: ("84e6943299d8a705398d53cd521cb21a75763fc4", "2a0dd534a2e152e6a7e402edf586517a492ae745"),
}
DEPENDENCY = dict.fromkeys((
    *DEPENDENCY_BLOBS, "scripts/declarations.py", "scripts/test_declarations.py",
    "docs/milestone-dispatch/declarations.md",
), "M")
POSTGREX_BASE = "8797614fc8719d013ef72babd59e39ef98450308"
POSTGREX_TREE = "92bf3046cb3362edc78f72805fee02d853f2e632"
POSTGREX_BLOBS = {
    "mix.lock": ("f710737b7f5637234131d7bc250238dec0f2cafe", "ae9fef78ed7038890766454d822dd35592eb4809"),
}
POSTGREX = dict.fromkeys((
    "mix.lock", "scripts/declarations.py", "scripts/test_declarations.py", "docs/milestone-dispatch/declarations.md",
), "M")
VIEWS_BASE = "734a39191179da8e73cd5edaa4789959535aff92"
VIEWS_REPORT = "3a0ae7d3cd5dba27eea1e98653bd99ac1d89edf894f1e12a0d25a3a9bc8a4112"
VIEWS_CANDIDATE = "5f5ef69a3e406263ffd38e0d398a05688f5ed11e"
TASK_BASE = "0b65d4a5ca98a8fefe74507bc831dc8282c7b3e8"
TASK_TREE = "f61e91756cfcafc90b00f8548ce0a66a74ef338b"
TASK_BLOBS = {
    FIXTURE: ("341815815c67c3deb955e739d970fe932ecff705", "790fe225de81dc5792d13240401658fe68be7aa6"),
}
TASK_TOOLING = dict.fromkeys((
    "scripts/contract_gate.py", "scripts/factory.py", "scripts/declaration_model.exs",
    "scripts/declarations.py", "scripts/declaration_api_test.exs", "scripts/test_contract_gate.py",
    "scripts/test_declarations.py", "scripts/prove_declaration.py", "docs/milestone-dispatch.md",
    "docs/milestone-dispatch/declarations.md", FIXTURE,
), "M")
AGGREGATE_BASE = "079b5714e765c70c33bf5e1462e02a341335373b"
AGGREGATE_TREE = "f4360018eaa21948353badc09a84d6bc781d3184"
AGGREGATE_TOOLING = {path: status for path, status in TASK_TOOLING.items() if path != FIXTURE}
AGGREGATE_INVENTORY = "96fc6e2f88c5984e3fa39b4ba1e184be164ac769f9d1791ec935e8f3113cbb20"
# Canonical event lists through playtest. Final handoff cards name the later integrated tree.
PRIOR_B2 = {
    "GRO-236": "33bec4d14afb34958407f746b0cebf009e5bf4d03ba20a7d040603f87d513c15",
    "GRO-279": "a0bf4b01b6448b3dd60d01e410aeaa0e3fb92c14d333a18f899a1178d32d3303",
    "GRO-281": "476ff80ec83678a0fc231784db47410ed158aeaba76a6d1924754311a3087c6f",
    "GRO-80": "b46c1e17b9fc9d9aabdf768739f54f39a0695391fc98defe443f0327224ed03a",
    "GRO-84": "48d3a029a40cd3e2aa27550cfa5013150ae25e75a8cfa74ab5d08a51d0a74e80",
}
DEPENDENCY_ISSUES = {"GRO-274", "GRO-275"}
TOOLING_ISSUES = {"GRO-251", "GRO-268", "GRO-281", "GRO-282"} | DEPENDENCY_ISSUES


def tooling_changes(parent, candidate, inventory=TOOLING):
    raw = subprocess.check_output(["git", "diff", "--raw", "--no-abbrev", "--no-renames",
                                   "-z", parent, candidate, "--"]).decode().split("\0")
    require(raw.pop() == "" and raw and len(raw) % 2 == 0, "missing tooling changes")
    changes = {}
    for header, path in zip(raw[::2], raw[1::2]):
        old, new, before, after, status = header.removeprefix(":").split()
        expected = inventory.get(path) if parent == TOOLING_BASE else "M"
        require(path in inventory and path not in changes and status == expected and new == "100644"
                and old == ("000000" if status == "A" else "100644"), "unexpected tooling change")
        changes[path] = [old, new, before, after, status]
    return changes


def tooling_manifest(record):
    base = assessment(record)
    issue = record["issue"]
    expected, inventory = {
        "GRO-251": (TOOLING_BASE, TOOLING),
        "GRO-268": (SIGNED_BASE, SIGNED_TOOLING),
        "GRO-274": (DEPENDENCY_BASE, DEPENDENCY),
        "GRO-275": (POSTGREX_BASE, POSTGREX),
        "GRO-281": (TASK_BASE, TASK_TOOLING),
        "GRO-282": (AGGREGATE_BASE, AGGREGATE_TOOLING),
    }.get(issue, (None, None))
    milestone = "B2" if issue in ("GRO-281", "GRO-282") else "B1"
    require(issue in TOOLING_ISSUES and record["milestone"] == milestone
            and base == expected
            and record["events"][1]["changes"] == [], "wrong tooling assessment")
    if issue == "GRO-268":
        require(git("rev-parse", base + "^{tree}") == SIGNED_TREE
                and [event["stage"] for event in record["events"][:3]] == ["prepare", "impact", "build"]
                and sum(event["stage"] == "build" for event in record["events"]) == 1,
                "wrong signed tooling base or build history")
    pins = {}
    if issue in DEPENDENCY_ISSUES or issue in ("GRO-281", "GRO-282"):
        tree, pins = {"GRO-274": (DEPENDENCY_TREE, DEPENDENCY_BLOBS),
                      "GRO-275": (POSTGREX_TREE, POSTGREX_BLOBS),
                      "GRO-281": (TASK_TREE, TASK_BLOBS),
                      "GRO-282": (AGGREGATE_TREE, {})}[issue]
        stages = [event["stage"] for event in record["events"]]
        expected_stages = ["prepare", "impact", "build", "review", "playtest"]
        require(record["flow"] == "issue" and git("rev-parse", base + "^{tree}") == tree
                and stages in (expected_stages, expected_stages + ["handoff"])
                and filled(record["events"][2].get("session"))
                and all(event.get("outcome") == "pass" for event in record["events"]),
                "wrong tooling base or build history")
    parent = base
    ancestry = []
    for build in record["events"]:
        if build["stage"] != "build":
            continue
        sha = build["sha"]
        require(re.fullmatch("[0-9a-f]{40}", sha) and build["contractBase"] == base
                and git("show", "-s", "--format=%P", sha) == parent,
                "missing tooling build or wrong parent")
        ancestry.append(dict(parent=parent, sha=sha, tree=git("rev-parse", sha + "^{tree}"),
                             changes=tooling_changes(parent, sha, inventory)))
        parent = sha
    require(ancestry and parent == record["events"][-1]["sha"], "wrong tooling candidate")
    changes = tooling_changes(base, parent, inventory)
    require(changes.keys() == inventory.keys(), "incomplete tooling transition")
    if issue == "GRO-282":
        require(digest({p: row[2] for p, row in changes.items()}) == AGGREGATE_INVENTORY,
                "unexpected assessed tooling blobs")
    for path, blobs in pins.items():
        require(tuple(changes[path][2:4]) == blobs, f"wrong transition blobs for {path}")
    diff = subprocess.check_output(["git", "diff", "--binary", "--full-index", "--no-renames",
                                    "--no-ext-diff", "--no-textconv", base, parent, "--"])
    return dict(issue=issue, milestone=milestone, base=base, baseTree=git("rev-parse", base + "^{tree}"),
                candidate=parent, ancestry=ancestry, allowlist=inventory, changes=changes,
                diff=hashlib.sha256(diff).hexdigest(), protectedDiff=protected_diff(base, parent))


def verify_tooling(record):
    manifest = tooling_manifest(record)
    key = record["issue"].replace("-", "_") + "_MANIFEST"
    checks = TOOLING_CHECKS | {"locked", "audit"} if record["issue"] in DEPENDENCY_ISSUES else TOOLING_CHECKS
    path = Path(os.environ.get(key, ""))
    require(path.is_absolute() and path.is_file() and not path.resolve().is_relative_to(Path.cwd()),
            "missing external tooling manifest")
    proof = json.loads(path.read_text(), object_pairs_hook=unique_keys)
    require(proof["authorized"] is True and proof["manifest"] == manifest
            and proof["checks"].keys() == checks
            and all(type(v) is int and v == 0 for v in proof["checks"].values()),
            "stale or unsuccessful tooling verification")
    events = record["events"]
    index = max(i for i, e in enumerate(events) if e["stage"] == "build")
    sessions = {e["session"] for e in events[:index + 1] if "session" in e}
    if record["issue"] == "GRO-282":
        require(len(events) >= index + 3, "missing independent tooling check")
        impact = events[index + 1].get("impactLog", {})
        red = impact.get("redSession")
        require(impact.get("risk") == "broad" and impact.get("sha") == manifest["candidate"]
                and filled(red) and red not in sessions, "missing independent transition challenge")
        sessions.add(red)
    for offset, stage in enumerate(("review", "playtest"), 1):
        require(index + offset < len(events), "missing independent tooling check")
        event = events[index + offset]
        require(event == proof[stage] and event["stage"] == stage and event["outcome"] == "pass"
                and event["sha"] == manifest["candidate"] and filled(event["session"])
                and event["session"] not in sessions and event.get("manifest") == digest(manifest)
                and event.get("protectedDiff") == manifest["protectedDiff"]
                and filled(event.get("fixtureReview")), "missing or stale independent tooling check")
        sessions.add(event["session"])


def normal_revision(record):
    if record.get("issue") in TOOLING_ISSUES:
        verify_tooling(record)
        return None
    base = assessment(record)
    events = record["events"]
    revision = next((e["sha"] for e in reversed(events) if e["stage"] == "contract_review"
                     and e["outcome"] == "pass"), base)
    registration = {}
    if revision != base:
        require(git("merge-base", base, revision) == base, "unrelated reviewed revision")
        files = git("diff", "--no-renames", "--name-only", base, revision).splitlines()
        contract_files(files)
        registration = registrations(base, files)
    parent = revision
    for index, event in enumerate(events):
        if event["stage"] == "build":
            candidate = event["sha"]
            require(event["contractBase"] == revision and git("merge-base", parent, candidate) == parent,
                    "unrelated implementation build")
            implementation_changes(revision, candidate, registration)
            parent = candidate
            last_build = index
    require(parent == events[-1]["sha"], "wrong normal candidate")
    evidence = protected_diff(revision, parent)
    if evidence:
        review = events[last_build + 1]
        require(review["stage"] == "review" and review["outcome"] == "pass" and review["sha"] == parent
                and review["session"] != events[last_build]["session"]
                and review.get("protectedDiff") == evidence and filled(review.get("fixtureReview")),
                "missing or stale protected diff or fixture review")
    return revision if revision != base else None


def report_digest(prefix, model):
    cases = prefix["events"][-1]
    registration = registrations(cases["sha"], patch(cases)) if "patch" in cases else {}
    return digest([prefix, model, registration]) if registration else digest([prefix, model])


def verify_report(record, model):
    review = next(e for e in reversed(record["events"]) if e["stage"] == "contract_review")
    spec, _, prefix = checkpoint(record)
    if aggregate(spec):
        expected = dict(reviewed_models(review), difference=review["difference"])
        require(model == expected or model == expected["afterModel"], "compiled aggregate differs from review")
        model = expected
    elif existing(spec):
        expected = reviewed_models(review)
        require(model == expected or model == expected["afterModel"],
                "compiled task model differs from review")
        model = expected
    require(report_digest(prefix, model) == review["report"],
            "compiled candidate differs from the reviewed declaration")


def reviewed(record, previous, retained, *, historical=None):
    candidate = record["events"][-1]["sha"]
    spec, cases, _ = checkpoint(record)
    require(cases["sha"] == assessment(record), "wrong declaration base")
    files = patch(cases)
    check_inventory(cases["sha"], files, spec)
    parent = cases["sha"]
    for event in record["events"]:
        if event["stage"] == "build":
            require(git("show", "-s", "--format=%P", event["sha"]) == parent,
                    "integration lost authorized build ancestry")
            compare(cases["sha"], event["sha"], files)
            parent = event["sha"]
    require(parent == candidate, "unreviewed integration candidate")
    model = isolated(cases["sha"], files, spec, cases, previous, retained, historical=historical)
    verify_report(record, model)
    return model["afterModel"] if existing(spec) or aggregate(spec) else model


def frozen_paths(start, end, paths):
    # Endpoint comparisons alone miss reverted edits and changes on merged branches.
    require(git("merge-base", start, end) == start, "unrelated tooling interval")
    expected = git("ls-tree", start, "--", *paths)
    for sha in git("rev-list", start + ".." + end).splitlines():
        require(git("ls-tree", sha, "--", *paths) == expected, "tooling or lock changed outside verified transition")


def dependency_integration(candidate, head):
    # The reviewed child can be checked directly or land via an unchanged no-ff merge.
    base = git("rev-parse", candidate + "^")
    landing = git("rev-list", "--first-parent", "--reverse", "--parents", base + ".." + head).splitlines()
    require(landing and (landing[0].split() == [candidate, base] or (
        landing[0].split()[1:] == [base, candidate]
        and git("rev-parse", landing[0].split()[0] + "^{tree}") == git("rev-parse", candidate + "^{tree}")))
        and all(base not in row.split()[2:] for row in landing[1:]),
        "wrong dependency integration parents or tree")


def check_interval(revision, start, end, lock):
    require(git("merge-base", start, revision) == start and git("merge-base", revision, end) == revision
            and git("rev-parse", revision + ":mix.lock") == lock, "wrong dependency interval or lock")


def replay_revisions(ordered, revisions, first, head, repair, update):
    # Bind each compile to its interval before running any archived project.
    current = Path(os.getenv("MIX_DEPS_PATH", "deps")).absolute()
    transitions = [r for r in (repair, update) if r]
    roots = [historical_root(current.resolve(), r["issue"]) for r in transitions]
    if update:
        require(not roots[0].is_relative_to(roots[1]) and not roots[1].is_relative_to(roots[0]),
                "shared historical trees")
        check_dependencies(current, Path.cwd() / "_build/dev/lib", "1.2.17", "0.23.1")
    roots.append(None)
    ends = [assessment(r) for r in transitions] + [head]
    locks = [git("rev-parse", end + ":mix.lock") for end in ends] if repair else []
    start, index = first, 0
    pending = []
    for record in ordered:
        if record["issue"] in DEPENDENCY_ISSUES:
            require(index < len(transitions) and record is transitions[index], "misordered dependency transition")
            start = record["events"][-1]["sha"]
            index += 1
            continue
        revision = assessment(record) if opted_in(record) else revisions[record["issue"]]
        if revision:
            if repair:
                check_interval(revision, start, ends[index], locks[index])
            pending.append((record, revision, roots[index]))
    require(index == len(transitions), "missing dependency transition")
    return pending


def task_transition(record, patches, head, successor=None):
    views = [r for r in patches if r["issue"] == "GRO-279"]
    require(len(views) == 1 and views[0]["milestone"] == "B2"
            and assessment(views[0]) == VIEWS_BASE and views[0]["events"][-1]["sha"] == VIEWS_CANDIDATE
            and next((e.get("report") for e in reversed(views[0]["events"])
                      if e["stage"] == "contract_review"), None) == VIEWS_REPORT,
            "missing reviewed opportunity views")
    child = record["events"][-1]["sha"]
    dependency_integration(child, head)
    paths = TASK_TOOLING.keys() - {FIXTURE}
    frozen_paths(VIEWS_BASE, TASK_BASE, paths)
    frozen_paths(child, AGGREGATE_BASE if successor else head, paths)
    # Subsequent declaration builds may extend the fixture. Even a reverted edit
    # must have an approved build, including on branches merged into this head.
    allowed = {e["sha"] for r in patches if r not in views and not aggregate(specification(r)) for e in r["events"] if e["stage"] == "build"}
    for row in git("rev-list", "--parents", child + ".." + head).splitlines():
        sha, *parents = row.split()
        if sha not in allowed:
            require(any(not git("diff", "--name-only", parent, sha, "--", FIXTURE) for parent in parents),
                    "unreviewed fixture edit")


def aggregate_transition(records, transition, head):
    candidate = transition["events"][-1]["sha"]
    dependency_integration(candidate, head)
    frozen_paths(candidate, head, AGGREGATE_TOOLING)
    for issue, expected in PRIOR_B2.items():
        matches = [r for r in records if r["issue"] == issue]
        require(len(matches) == 1 and matches[0]["milestone"] == "B2", "missing prior B2 history")
        events = matches[0]["events"]
        prefix = events[:-1] if events[-1]["stage"] == "handoff" else events
        require(digest(prefix) == expected, "stale prior B2 history")
    for record in records:
        if aggregate(specification(record)):
            require(git("merge-base", candidate, assessment(record)) == candidate,
                    "declaration predates tooling transition")


def integrated(records, head):
    patches = [r for r in records if opted_in(r)]
    tooling = {}
    for record in records:
        issue = record.get("issue")
        if issue in TOOLING_ISSUES:
            require(issue not in tooling and patches and not opted_in(record)
                    and record["events"][-1]["stage"] != "decision",
                    "expected tooling transition after declarations")
            tooling[issue] = record
    successor = tooling.get("GRO-282")
    if any(aggregate(specification(r)) and r["milestone"] == "B2" for r in patches):
        require(successor, "missing aggregate tooling transition")
    if successor:
        require("GRO-281" in tooling, "missing prior tooling transition")
    if any(existing(specification(r)) for r in patches):
        require("GRO-281" in tooling, "missing existing command tooling transition")
    if "GRO-268" in tooling:
        require("GRO-251" in tooling, "missing earlier tooling transition")
    repair = tooling.get("GRO-274")
    if repair:
        require("GRO-268" in tooling, "missing signed tooling transition")
    update = tooling.get("GRO-275")
    if update:
        require(repair, "missing LiveView dependency transition")
    if not patches:
        return
    clean(head)
    # Earlier normal changes already belong to the first assessed declaration base.
    first = min((assessment(r) for r in patches), key=lambda sha: int(git("rev-list", "--count", sha)))
    changes = patches.copy()
    revisions = {}
    for record in records:
        if opted_in(record) or record["events"][-1]["stage"] == "decision":
            continue
        candidate = record["events"][-1]["sha"]
        if git("merge-base", candidate, first) == candidate:
            require(record["issue"] not in TOOLING_ISSUES, "missing earlier declaration evidence")
            continue
        require(git("merge-base", candidate, head) == candidate, "unrelated implementation candidate")
        revision = normal_revision(record)
        if record["issue"] == "GRO-281":
            task_transition(record, patches, head, successor)
        elif record["issue"] == "GRO-282":
            aggregate_transition(records, record, head)
        elif record["issue"] == "GRO-251":
            frozen_paths(candidate, SIGNED_BASE if "GRO-268" in tooling else head, TOOLING)
        elif record["issue"] == "GRO-268":
            frozen_paths(candidate, DEPENDENCY_BASE if repair else head, TOOLING | SIGNED_TOOLING)
        elif record["issue"] in DEPENDENCY_ISSUES:
            dependency_integration(candidate, head)
            paths = (TOOLING | SIGNED_TOOLING | DEPENDENCY).keys() - {LAYOUT}
            if record is repair:
                frozen_paths(candidate, POSTGREX_BASE if update else head, paths)
            else:
                frozen_paths(candidate, head, paths | POSTGREX.keys())
        if revision or protected_diff(assessment(record), candidate):
            changes.append(record)
            revisions[record["issue"]] = revision
    ordered = review_chain(changes, head)
    frozen_paths(first, DEPENDENCY_BASE if repair else head, ["mix.lock"])
    pending = replay_revisions(ordered, revisions, first, head, repair, update)
    previous = None
    retained = Counter()
    for record, revision, historical in pending:
        if opted_in(record):
            previous = reviewed(record, previous, retained, historical=historical)
        else:
            previous = isolated(revision, retained=retained, historical=historical)
    executable(patches, committed=True, expected=previous)
    clean(head)


def unique_keys(items):
    result = dict(items)
    require(len(result) == len(items), "duplicate JSON key")
    return result

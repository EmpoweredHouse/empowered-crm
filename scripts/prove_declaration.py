"""Run disposable GRO-248 regression fixtures against the worker's real locked engine."""
from contextlib import chdir
import json
import os
from pathlib import Path
import subprocess
import tempfile
import sys

import declarations as d
import factory

COMPANIES = "lib/crm/contracts/companies.ex"
PROBE = "lib/crm/contracts/probe.ex"
TEST = "test/crm/contracts/probe_test.exs"
PROBE_TEST = """defmodule Crm.Contracts.ProbeTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.Probe
end
"""
SPEC = dict(commands=["add_probe", "probe_owner"], invariants=["owner_required"])
CASES = dict(success={"add_probe": "a member adds a probe", "probe_owner": "a member probes"},
             rejected={"owner_required": "a probe needs an owner"})
UNIT = '''defmodule Crm.Contracts.Probe do
  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.probe"

  aggregate :probe, "Probe" do
    identity(:probe_id, generated: :uuid)
    command(:add_probe, "Add probe", by: :member, creates: true, emits: :probe_added)
    event(:probe_added, "Probe added")
  end

  scenario "a member adds a probe" do
    command(:add_probe)
    expect(:probe_added)
  end
end
'''


DOMAIN = "lib/crm/domain.ex"
ADMIN_UNIT = UNIT.replace('command(:add_probe, "Add probe", by: :member, creates: true, emits: :probe_added)', """
    invariant(:valid_probe, "A probe cannot be blocked")

    command :add_probe, "Add probe",
      by: :administrator,
      creates: true,
      emits: :probe_added,
      rejects: :valid_probe do
      field(:name, :string)
    end""").replace('a member adds a probe', 'an administrator adds a probe').replace(
    'command(:add_probe)', 'command(:add_probe, %{name: "allowed"})').rsplit("end", 1)[0] + """
  scenario "a blocked probe is refused" do
    command(:add_probe, %{name: "blocked"})
    rejected(:valid_probe)
  end
end
"""
PROBE_HANDLER = """defmodule Crm.Probe do
  use Crm.Contracts.Probe, aggregate: :probe

  @impl true
  def add_probe(%AddProbe{name: "blocked"}, _state), do: reject(:valid_probe)
  def add_probe(%AddProbe{probe_id: id}, _state), do: emit(%ProbeAdded{probe_id: id})
end
"""
PROBE_REQUESTS = """
  def requests("add_probe", _token) do
    %{success: %{name: "allowed"}, rejection: %{}, refusals: %{"valid_probe" => %{name: "blocked"}}}
  end
end
"""


QUERIES = dict(queries=["probe_company", "probe_companies"],
               queryInputs={"probe_company": {"company_id": "company-1"}})
QUERY_SOURCE = """
  query :probe_company, "Probe one", reads: :companies, by: :member, returns: :one do
    param(:company_id, {:id, :company})
    param(:candidate_id, :string, optional: true)
  end

  query(:probe_companies, "Probe all", reads: :companies, by: :member)
"""
QUERY_REQUESTS = '''
  def requests("probe_company", token) do
    id = create(token, "crm.add_company", %{name: "Query probe"}, "company_id")
    %{
      success: %{company_id: id},
      expected: %{"company_id" => id, "name" => "Query probe"},
      read_grants: ~w(crm.list_companies crm.find_company crm.list_people crm.find_person)
    }
  end

  def requests("probe_companies", token) do
    create(token, "crm.add_company", %{name: "Outside selection"}, "company_id")
    rows =
      for name <- ["Selected B", "Selected A"] do
        id = create(token, "crm.add_company", %{name: name}, "company_id")
        %{"company_id" => id, "name" => name}
      end

    %{success: %{}, expected: rows}
  end
'''


def query_handlers():
    path = Path("lib/crm/authorizer.ex")
    marker = '  def authorize(actor, %{kind: :query, capability: "crm.last_contacts"}'
    path.write_text(path.read_text().replace(marker, '''  def authorize(actor, %{kind: :query, capability: "crm.probe_company"} = request) do
    if companies?(actor) and people?(actor),
      do: Auth.authorize(actor, request),
      else: {:error, :forbidden}
  end

''' + marker))
    folder = Path("lib/crm/companies")
    for source, target in [("find_company", "probe_company"), ("list_companies", "probe_companies")]:
        body = (folder / (source + ".ex")).read_text()
        body = body.replace(source, target).replace(source.title().replace("_", ""), target.title().replace("_", ""))
        body = body.replace("%ProbeCompanies{in_trash: in_trash}", "%ProbeCompanies{}").replace(
            "deleted = in_trash == true", "deleted = false")
        body = body.replace("r.deleted == ^deleted", 'r.deleted == ^deleted and like(r.name, "Selected %")')
        (folder / (target + ".ex")).write_text(body)


def prove_queries(base, spec):
    inventory = Path(d.CAPABILITIES)
    inventory.write_text(d.capabilities(base, dict(commands=spec["commands"])))
    env = dict(os.environ, MIX_ENV="test", DECLARATION_COMMANDS="[]", DECLARATION_REFUSALS="{}",
               DECLARATION_QUERIES=json.dumps(spec["queryInputs"] | {"probe_companies": {}}),
               DECLARATION_RECEIPT=str(Path("_build/query-passed").resolve()))

    def refused(test, reason):
        result = subprocess.run(["mise", "exec", "--", "mix", "test", test], env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if not result.returncode or reason not in result.stdout:
            raise ValueError(result.stdout[-2000:])
        print("Refused:", reason, flush=True)

    refused(d.CAPABILITIES, "no entry for: crm.probe_companies, crm.probe_company")
    inventory.write_text(d.capabilities(base, spec))
    api = "scripts/declaration_api_test.exs"

    def reject_change(path, old, new, reason):
        original = path.read_text()
        d.require(old in original, "missing mutation target " + old)
        path.write_text(original.replace(old, new))
        refused(api, reason)
        d.require(not Path(env["DECLARATION_RECEIPT"]).exists(), "broken query passed")
        path.write_text(original)

    authorizer = Path("lib/crm/authorizer.ex")
    combined = "companies?(actor) and people?(actor)"
    reject_change(authorizer, combined, "people?(actor)", "allowed without crm.list_companies")
    reject_change(authorizer, combined, "companies?(actor)", "allowed without crm.list_people")

    reject_change(Path(d.FIXTURE), "read_grants: ~w(crm.list_companies",
                  "read_grants: ~w(crm.probe_company crm.list_companies", "invalid companion grant")
    many = Path("lib/crm/companies/probe_companies.ex")
    reject_change(many, ' and like(r.name, "Selected %")', "", "unexpected query rows")
    print("Rejected extra unselected row", flush=True)
    reject_change(many, 'like(r.name, "Selected %")', 'r.name == "Selected A"', "unexpected query rows")
    print("Rejected missing selected row", flush=True)
    reject_change(many, "    )\n  end", "    ) |> then(fn [a, _b] -> [a, a] end)\n  end",
                  "unexpected query rows")
    print("Rejected duplicate result row", flush=True)
    reject_change(Path(d.FIXTURE), "expected: rows", "expected: rows ++ rows", "Enum.uniq(expected)")
    reject_change(Path("lib/crm/companies/probe_company.ex"), "r.company_id == ^id",
                  "r.company_id != ^id", "unexpected query rows")
    print("Rejected wrong result for probe_company", flush=True)
    reject_change(many, "deleted = false", "deleted = true", "unexpected query rows")
    print("Rejected wrong result for probe_companies", flush=True)
    d.mix(".", "test", api, "--warnings-as-errors", env=env)
    d.require(json.loads(Path(env["DECLARATION_RECEIPT"]).read_text()) ==
              ["success", [], sorted(spec["queries"])], "missing query proof")
    print("Verified combined member grants, each grant denial, required 422 and exact one/many 200 without writes", flush=True)

    # Exercise both administrator paths without weakening the single-action proof.
    contract, fixture = Path(COMPANIES), Path(d.FIXTURE)
    saved = {path: path.read_text() for path in (contract, fixture, authorizer)}
    contract.write_text(saved[contract].replace('query :probe_company, "Probe one", reads: :companies, by: :member',
                                                'query :probe_company, "Probe one", reads: :companies, by: :administrator'))
    authorizer.write_text(saved[authorizer].replace('%{kind: :query, capability: "crm.probe_company"} = request) do',
        '%{capability: cap} = request) when cap in ~w(crm.probe_company crm.add_probe) do'))
    grants = "~w(crm.list_companies crm.find_company crm.list_people crm.find_person)"
    fixture.write_text(saved[fixture].replace('success: %{name: "allowed"}',
                                              'read_grants: ' + grants + ', success: %{name: "allowed"}'))
    d.require(all(path.read_text() != original for path, original in saved.items()), "admin setup drift")
    env.update(DECLARATION_RECEIPT=str(Path("_build/admin-passed").resolve()),
               DECLARATION_COMMANDS='["add_probe"]')
    for bad, reason in [("crm.find_company", "Enum.uniq(reads)"), ("crm.add_probe", "invalid companion"),
                        ("crm.invented", "invalid companion"), ("crm.add_company", "invalid companion"),
                        ("crm.find_company:scoped", "invalid companion")]:
        reject_change(fixture, grants, grants[:-1] + " " + bad + ")", reason)
    reject_change(authorizer, combined, "people?(actor)", "allowed without crm.list_companies")
    d.mix(".", "test", api, "--warnings-as-errors", env=env)
    d.require(json.loads(Path(env["DECLARATION_RECEIPT"]).read_text()) ==
              ["success", ["add_probe"], sorted(spec["queries"])], "missing admin proof")
    for path, original in saved.items():
        path.write_text(original)
    print("Verified exact administrator command and query grants and each omission", flush=True)


def inject(fixture, probes):
    marker = "  def requests("
    return fixture.replace(marker, probes + "\n" + marker, 1)


def existing(source, name="probe_owner"):
    start = source.index("    command :assign_account_owner")
    end = source.index("    end\n", start) + len("    end\n\n")
    new = source[start:end].replace("assign_account_owner", name).replace(
        "rejects: :only_an_active_company,", "rejects: [:only_an_active_company, :owner_required],", 1)
    title = "a member probes" if name == "probe_owner" else "a member verifies"
    scenarios = f'''
  scenario "{title}" do
    given(:added, %{{name: "Example"}})
    command(:{name}, %{{account_owner_id: "member-tim"}})
    expect(:account_owner_assigned, %{{account_owner_id: "member-tim"}})
  end
'''
    if name == "probe_owner":
        new = '    invariant(:owner_required, "A probe needs an owner")\n\n' + new
        scenarios += '''
  scenario "a probe needs an owner" do
    given(:added, %{name: "Example"})
    command(:probe_owner)
    rejected(:owner_required)
  end
'''
    return source[:start] + new + source[start:].rsplit("end", 1)[0] + scenarios + "end\n"


def prove(root):
    env = dict(os.environ, MIX_ENV="test",
               MIX_DEPS_PATH=str(Path(os.getenv("MIX_DEPS_PATH", "deps")).resolve()))
    for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
        env.pop(key, None)
    archive = subprocess.check_output(["git", "archive", "HEAD"])
    subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    d.link_dependencies(root, "test")

    def check(*args, failure=None):
        result = subprocess.run(["mise", "exec", "--", "mix", *args], cwd=root, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if failure:
            d.require(result.returncode and failure in result.stdout, "expected " + failure)
            print("Refused:", failure, flush=True)
        else:
            if result.returncode:
                print(result.stdout[-1500:])
                result.check_returncode()

    source = (root / COMPANIES).read_text()
    (root / PROBE).write_text(UNIT)
    (root / TEST).write_text(PROBE_TEST)
    check("test", TEST, failure="no module implements aggregate :probe")
    check("ehos_contract.schema")
    files = {COMPANIES: existing(source), PROBE: UNIT, TEST: PROBE_TEST,
             d.LOCK: (root / d.LOCK).read_text()}
    (root / COMPANIES).write_text(files[COMPANIES])
    check("compile", "--warnings-as-errors", failure="I2: Crm.Companies.Company does not define probe_owner/2")
    d.paths(files)
    guard = d.ROOT / "declaration_model.exs"
    hidden = root / "patch" / PROBE
    hidden.parent.mkdir(parents=True)
    hidden.write_text(UNIT.rsplit("end", 1)[0] + "  def hidden, do: :ok\nend\n")
    (root / COMPANIES).write_text(source)
    check("run", "--no-start", guard, "guard", "patch/" + PROBE, failure="non-declaration expression")
    for form in ["publish(:probe_added)", "promise(:probe_added)"]:
        hidden.write_text(UNIT.rsplit("end", 1)[0] + "  " + form + "\nend\n")
        check("run", "--no-start", guard, "guard", "patch/" + PROBE, failure="non-declaration expression")
    print("Isolated model:", d.isolated("HEAD", files, SPEC, CASES), flush=True)
    before, after = files[COMPANIES].split("event :added,", 1)
    incompatible = before + "event :added," + after.replace("field(:address, :address", "field(:address, :string", 1)
    try:
        d.isolated("HEAD", {**files, COMPANIES: incompatible}, SPEC, CASES)
    except subprocess.CalledProcessError as error:
        d.require(error.cmd[-1] == "ehos_contract.schema", "unexpected failure before schema")
    else:
        raise ValueError("incompatible event accepted")

    (root / COMPANIES).write_text(files[COMPANIES])
    (root / PROBE).unlink()
    (root / TEST).unlink()
    (root / d.LOCK).write_bytes(Path(d.LOCK).read_bytes())
    api = "scripts/declaration_api_test.exs"
    (root / api).write_bytes(Path(api).read_bytes())
    fixture = root / "test/support/declaration_fixtures.ex"
    company = root / "lib/crm/companies/company.ex"
    implementation = company.read_text()
    start = implementation.index("  @impl true\n  def assign_account_owner")
    end = implementation.index("  @impl true", start + 1)
    handler = implementation[start:end].replace("assign_account_owner", "probe_owner").replace(
        "AssignAccountOwner", "ProbeOwner")
    handler = handler.replace("  def probe_owner", """  def probe_owner(%ProbeOwner{account_owner_id: nil}, _state), do: reject(:owner_required)

  def probe_owner""")
    company.write_text(implementation[:start] + handler + implementation[start:])
    (root / d.CAPABILITIES).write_text(d.capabilities("HEAD", {"commands": ["probe_owner"]}))
    original = fixture.read_text()
    fixture.write_text(inject(original, '''
  def requests("probe_owner", token) do
    active = create(token, "crm.add_company", %{name: "Active"}, "company_id")
    deleted = create(token, "crm.add_company", %{name: "Deleted"}, "company_id")
    accepted(command(token, "crm.delete_company", %{company_id: deleted}, Ecto.UUID.generate()))
    %{
      success: %{company_id: active, account_owner_id: "member-tim"},
      rejection: %{company_id: deleted},
      refusals: %{"owner_required" => %{company_id: active}}
    }
  end
'''))
    env.update(DECLARATION_REFUSALS=json.dumps({"probe_owner": ["owner_required"]}),
               DECLARATION_COMMANDS=json.dumps(["probe_owner"]), DECLARATION_RECEIPT=str(root / "passed"))
    company.write_text(implementation[:start] + handler.replace("command.account_owner_id", "nil")
                       + implementation[start:])
    check("test", "test/crm/contracts/companies_test.exs", failure="test scenario: a member probes")
    company.write_text(implementation[:start] + handler + implementation[start:])
    check("test", "test/crm/contracts", "--warnings-as-errors")
    check("test", api, "--warnings-as-errors")
    receipt = root / "passed"

    def incomplete():
        if receipt.exists():
            results = receipt.read_text().splitlines()
            receipt.unlink()
            return sorted(results) != ['["probe_owner","owner_required"]', '["success",["probe_owner"],[]]']
        return True

    d.require(not incomplete(), "missing API case")
    good = fixture.read_text()
    fixture.write_text(good.replace("active = create(token,", 'active = create(EhosContract.Auth.Testing.credential("reader", []),'))
    check("test", api, "--warnings-as-errors", failure="403")
    d.require(incomplete(), "wrong credentials passed")
    fixture.write_text(good.replace('"owner_required" => %{company_id: active}', '"owner_required" => %{}'))
    check("test", api, "--warnings-as-errors", failure="invalid")
    d.require(incomplete(), "malformed refusal passed")
    fixture.write_text(good.replace('"owner_required" => %{company_id: active}',
                                    '"owner_required" => %{company_id: deleted}'))
    check("test", api, "--warnings-as-errors", failure="only_an_active_company")
    d.require(incomplete(), "wrong business refusal passed")
    fixture.write_text(good.replace("rejection: %{company_id: deleted}",
                                    'rejection: %{company_id: active, account_owner_id: "member-tim"}'))
    check("test", api, "--warnings-as-errors", failure="right: 422")
    d.require(incomplete(), "failed API run issued a receipt")

    fixture.write_text(good)
    successive(root, source, implementation, handler, good)


def normal_query(records, title):
    base = d.git("rev-parse", "HEAD")
    source = Path(COMPANIES).read_text()
    start = source.index('  query :find_company,')
    source = source[:start] + source[start:].replace(source[start:].split('"')[1], title, 1)
    Path(COMPANIES).write_text(source)
    extra = Path("lib/crm/contracts/directory_views.ex")
    if not extra.exists():
        extra.write_text("""defmodule Crm.Contracts.DirectoryViews do
  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.directory_views"

  consumes(Crm.Contracts.Companies, [:added], as: [added: :company_added])
end
""")
    revision = snapshot()
    for path, content in d.registrations(base, [str(extra)]).items():
        Path(path).write_text(content)
    candidate = page_route(title.lower().replace(" ", "-"))
    records.append(history(base, ["query"], dict(commands=[], invariants=[]),
                           dict(sha=revision, success={}, rejected={}), "normal", candidate, len(records)))
    bind_review(records[-1])
    print("Reviewed normal query:", title, flush=True)


def fixture_impact(sha, reviewer):
    return dict(sha=sha, log="https://linear.app/empoweredhouse/document/synthetic-proof",
                changes="Synthetic declaration", consequences="Disposable fixture only",
                decision="Replay the proof", radius="Isolated repository",
                diagram="flowchart LR\n Declaration --> Replay",
                question="Does the replay check the declaration?", answer="Check the receipt",
                simplicity="Use the fixture", verification="Synthetic replay",
                risk="broad", redSession="challenge-" + reviewer)


def history(base, changes, spec, cases, model, candidate, index):
    def event(stage, outcome="pass", **fields):
        if stage in factory.REVIEWS:
            fields["impactLog"] = fixture_impact(fields["sha"], stage)
        return dict(stage=stage, outcome=outcome, **fields)

    declaration = "patch" in cases
    record = dict(flow="issue", milestone="B1", branch="milestone/b1", issue=f"GRO-{index+1}",
                  events=[event("prepare", claims=["fixture"], blockers=[], brief="fixture"),
                          event("impact", "change", changes=changes, base=base, assessment="fixture"),
                          event("specify", "pass" if declaration else "internal",
                                proposal="fixture", replay="additive", **spec)])
    events = record["events"]
    if declaration:
        events.append(event("owner", proposal="fixture", owner="synthetic", human="synthetic"))
    events.append(event("scenarios", session="author", proposal="fixture", **cases))
    report = d.report_digest(record, model) if declaration else model
    binding = dict(patch=cases["patch"]) if declaration else {}
    checks = d.CHECK_NAMES if declaration else ["compile", "contract", "schema", "scenarios"]
    events.extend([
        event("validate", sha=cases["sha"], report=report, checks=dict.fromkeys(checks, 0), **binding),
        event("contract_review", session="reviewer", findings="fixture", sha=cases["sha"],
              proposal="fixture", report=report, **binding),
        event("build", session="builder", tests="fixture", sha=candidate, contractBase=cases["sha"]),
        event("review", session="review", findings="fixture", fixtureReview="fixture", sha=candidate),
        event("playtest", session="tester", results="fixture", sha=candidate)])
    d.require(factory.next_stage(factory.load(), record)["stage"] == "handoff", "invalid fixture history")
    return record


def page_route(slug):
    router = Path(d.ROUTER)
    marker = '      live "/companies", CompaniesLive'
    router.write_text(router.read_text().replace(marker, f'      live "/{slug}", CompaniesLive\n' + marker))
    return snapshot()


def bind_review(record):
    build, review = record["events"][-3:-1]
    review["protectedDiff"] = d.protected_diff(build["contractBase"], build["sha"])


def ordinary(records, candidate):
    base = d.git("rev-parse", candidate + "^")
    record = dict(flow="issue", milestone="B1", branch="milestone/b1", issue=f"GRO-{len(records)+1}",
                  events=[
                      dict(stage="prepare", outcome="pass", claims=["fixture"], blockers=[], brief="fixture"),
                      dict(stage="impact", outcome="pass", base=base, assessment="fixture", changes=[]),
                      dict(stage="build", outcome="pass", session="builder", tests="fixture",
                           sha=candidate, contractBase=base),
                      dict(stage="review", outcome="pass", session="review", findings="fixture",
                           fixtureReview="fixture", sha=candidate, impactLog=fixture_impact(candidate, "review")),
                      dict(stage="playtest", outcome="pass", session="tester", results="fixture", sha=candidate)])
    bind_review(record)
    records.append(record)


def milestone(records, head):
    card = dict.fromkeys(["acceptance", "checks", "review", "recovery", "contract", "docs", "integration"], "proof")
    card.update(integratedSha=head, claims=[], unresolved=[], evidence=dict(ui=False, reason="synthetic", log="log"),
                ratings=dict.fromkeys(factory.load()["weights"], 4))
    completed = []
    for record in records:
        handoff = dict(stage="handoff", outcome="pass", sha=record["events"][-1]["sha"],
                       card=card, summary="fixture")
        completed.append({**record, "events": record["events"] + [handoff]})
    issues = [r["issue"] for r in completed]
    return dict(flow="milestone", milestone="B1", branch="milestone/b1", events=[
        dict(stage="prepare", outcome="pass", coordination="GRO-99", base=d.assessment(records[0])),
        dict(stage="brief", outcome="pass", brief="fixture", scenarios="examples", issues=issues),
        dict(stage="approval", outcome="pass", human="fixture"),
        dict(stage="dispatch", outcome="pass", issues=issues),
        dict(stage="integrate", outcome="pass", sha=head, checks="fixture"),
        dict(stage="handoff", outcome="pass", sha=head, summary="fixture", records=completed[::-1])])


def replay(records, head, refusal=None):
    result = subprocess.run([sys.executable, "-B", d.ROOT / "factory.py", "next"],
                            input=json.dumps(milestone(records, head)), text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if refusal and result.returncode and "Dispatch refused: " + refusal in result.stderr:
        print("Refused:", refusal, flush=True)
        return
    print(result.stderr, file=sys.stderr)
    result.check_returncode()
    d.require(not refusal and json.loads(result.stdout)["stage"] == "gate", "unexpected replay result")


def successive(root, source, implementation, handler, fixture):
    """Two synthetic review inputs in an ephemeral Git archive, never live receipts."""
    support = Path("test/support/declaration_fixtures.ex")
    company = Path("lib/crm/companies/company.ex")
    deps = Path(os.getenv("MIX_DEPS_PATH", "deps")).resolve()
    (root / "deps").symlink_to(deps)
    d.link_dependencies(root, "dev")
    with chdir(root):
        d.git("init", "-q")
        with Path(".git/info/exclude").open("a") as exclude:
            exclude.write("\n/deps\n")
        Path(COMPANIES).write_text(source)
        company.write_text(implementation)
        support.write_bytes(subprocess.check_output(["git", "-C", d.ROOT, "show", "HEAD:" + d.FIXTURE]))
        Path(d.CAPABILITIES).write_bytes(subprocess.check_output(
            ["git", "-C", d.ROOT, "show", "HEAD:" + d.CAPABILITIES]))
        (Path("patch") / PROBE).unlink()
        snapshot()
        records = []
        for name in ["probe_owner", "verify_owner"]:
            base = d.git("rev-parse", "HEAD")
            spec = dict(mode="declaration", commands=[name], invariants=["owner_required"] if not records else [])
            cases = dict(sha=base, success={name: "a member probes"},
                         rejected=CASES["rejected"] if not records else {})
            contract = existing(Path(COMPANIES).read_text(), name)
            if records:
                cases["success"][name] = "a member verifies"
            files = {COMPANIES: contract}
            if not records:
                spec.update(QUERIES)
                files[COMPANIES] = contract.rsplit("end", 1)[0] + QUERY_SOURCE + "end\n"
                query_handlers()
                fixture = inject(fixture, QUERY_REQUESTS)
                spec["commands"].append("add_probe")
                spec["invariants"].append("valid_probe")
                cases["success"]["add_probe"] = "an administrator adds a probe"
                cases["rejected"] = {**cases["rejected"], "valid_probe": "a blocked probe is refused"}
                files[DOMAIN] = Path(DOMAIN).read_text().replace('  actor(:member,',
                    '  actor(:administrator, :human, "Administrator")\n  actor(:member,')
                files[PROBE] = ADMIN_UNIT
                files[TEST] = PROBE_TEST
                Path("lib/crm/probe.ex").write_text(PROBE_HANDLER)
                fixture = inject(fixture, PROBE_REQUESTS.rsplit("end", 1)[0])
            files[d.CAPABILITIES] = d.capabilities(base, spec)
            for path, content in d.registrations(base, files).items():
                Path(path).write_text(content)
            for path, content in files.items():
                Path(path).write_text(content)
            marker = "  @impl true\n  def assign_account_owner"
            addition = handler.replace("probe_owner", name).replace("ProbeOwner", "VerifyOwner" if records else "ProbeOwner")
            company.write_text(company.read_text().replace(marker, addition + marker))
            support.write_text(fixture.replace('requests("probe_owner", token)',
                               'requests(name, token) when name in ["probe_owner", "verify_owner"]') if records else fixture)
            d.mix(".", "format", *files, company, support, "lib/crm/probe.ex")
            if not records:
                d.mix(".", "ehos_contract.schema")
                files[d.LOCK] = Path(d.LOCK).read_text()
                files[PROBE] = Path(PROBE).read_text()
                files[DOMAIN] = Path(DOMAIN).read_text()
                prove_queries(base, spec)
                d.mix(".", "format", "lib/crm/authorizer.ex", "lib/crm/companies/probe_companies.ex")
                d.mix(".", "test", TEST, d.CAPABILITIES, "--warnings-as-errors")
                d.mix(".", "test", "scripts/declaration_api_test.exs", "--warnings-as-errors",
                      env=dict(os.environ, DECLARATION_COMMANDS='["add_probe"]',
                               DECLARATION_REFUSALS='{"add_probe":["valid_probe"]}',
                               DECLARATION_RECEIPT=str(Path("_build/probe-passed").resolve())))
                d.require(sorted(Path("_build/probe-passed").read_text().splitlines()) ==
                          ['["add_probe","valid_probe"]', '["success",["add_probe"],[]]'],
                          "missing new-unit API proof")
                print("Verified new administrator unit and ordinary member denial", flush=True)
            files[COMPANIES] = Path(COMPANIES).read_text()
            cases["patch"] = d.digest(files)
            d.CACHE.mkdir(parents=True, exist_ok=True)
            (d.CACHE / (cases["patch"] + ".json")).write_text(json.dumps(files))
            model = d.isolated(base, files, spec, cases)
            changes = ["command"] if records else ["command", "actor", "event", "invariant", "query"]
            candidate = snapshot()
            d.compare(base, candidate, files)
            records.append(history(base, changes, spec, cases, model, candidate, len(records)))
            print("Synthetic addition:", name, model, flush=True)
            normal_query(records, "Company details" if name == "probe_owner" else "Company by ID")
        ordinary(records, page_route("directory"))
        Path("integration.txt").write_text("Unrelated synthetic work\n")
        head = snapshot()
        ordinary(records, head)
        replay(records[:1], head, "unreviewed")
        replay(records[:3], head, "unreviewed")
        replay(records[:-2], head, "unreviewed")
        review = records[-2]["events"][-2]
        saved = review.pop("protectedDiff")
        replay(records, head, "missing or stale protected diff")
        review["protectedDiff"] = saved
        replay(records, head)
        print("Verified factory gate with both declarations, administrator denial, normal builds and ordinary page", flush=True)
        reject_drift()
        inventory = Path(d.CAPABILITIES)
        approved = inventory.read_text()
        inventory.write_text(approved.replace('"crm.probe_company", :query', '"crm.probe_company", :command'))
        replay(records, snapshot(), "unreviewed")
        inventory.write_text(approved)
        router = Path(d.ROUTER)
        original = router.read_text()
        replay(records, page_route("unreviewed"), "unreviewed")
        router.write_text(original)
        helper = Path(d.API)
        original = helper.read_text()
        helper.write_text(original.replace("credential(subject, capabilities)", "credential(subject, [])"))
        wrong = snapshot()
        replay(records, wrong, "unreviewed")
        ordinary(records, wrong)
        replay(records, wrong, "unreviewed protected implementation paths")
        records.pop()
        helper.write_text(original)
        contract = Path(COMPANIES)
        contract.write_text(contract.read_text().replace('command(:probe_owner, %{account_owner_id: "member-tim"})',
                                                        'command(:probe_owner, %{account_owner_id: "other"})'))
        replay(records, snapshot(), "unreviewed")


def reject_drift():
    def compiled():
        destination = Path("_build/model.json")
        d.mix(".", "run", "--no-start", d.ROOT / "declaration_model.exs", "candidate", destination)
        return json.loads(destination.read_text())

    reviewed = compiled()
    for path, old, new in [
        (COMPANIES, 'query :probe_company, "Probe one"', 'query :probe_company, "Changed query"'),
        ("lib/crm/domain.ex", 'actor(:member, :human, "Workspace member")',
         'actor(:member, :human, "Another role")'),
        (COMPANIES, 'command(:probe_owner, %{account_owner_id: "member-tim"})',
         'command(:probe_owner, %{account_owner_id: "other"})'),
    ]:
        original = Path(path).read_text()
        Path(path).write_text(original.replace(old, new))
        changed = compiled()
        Path(path).write_text(original)
        try:
            d.coverage(reviewed, changed, dict(commands=[], invariants=[]), dict(success={}, rejected={}))
        except ValueError as exc:
            d.require("existing declaration" in str(exc), "unexpected drift failure")
            print("Refused: compiled drift in", path, flush=True)
        else:
            raise ValueError("accepted compiled drift in " + path)


def snapshot():
    d.git("add", "-A")
    d.git("-c", "user.name=Synthetic fixture", "-c", "user.email=fixture@example.invalid",
          "commit", "-qm", "Disposable declaration fixture")
    return d.git("rev-parse", "HEAD")


EMPLOYEE = """defmodule Crm.Contracts.Probe do
  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.probe"

  aggregate :probe, "Employee count example" do
    identity(:probe_id, generated: :uuid)
    invariant(:valid_company_employee_count, "Employee count cannot be negative")

    command :set_probe_employee_count, "Set employee count", by: :member, creates: true,
      emits: :employee_count_set, rejects: :valid_company_employee_count do
      field(:employee_count, :integer)
    end

    event :employee_count_set, "Employee count set" do
      field(:employee_count, :integer)
    end
  end

  scenario "zero is a valid count" do
    command(:set_probe_employee_count, %{employee_count: 0})
    expect(:employee_count_set, %{employee_count: 0})
  end

  scenario "negative count refused" do
    command(:set_probe_employee_count, %{employee_count: -1})
    rejected(:valid_company_employee_count)
  end
end
"""

EMPLOYEE_HANDLER = """defmodule Crm.Probe do
  use Crm.Contracts.Probe, aggregate: :probe

  @impl true
  def set_probe_employee_count(%SetProbeEmployeeCount{employee_count: n}, _) when n < 0,
    do: reject(:valid_company_employee_count)

  def set_probe_employee_count(c, _),
    do: emit(%EmployeeCountSet{probe_id: c.probe_id, employee_count: c.employee_count})
end
"""

EMPLOYEE_REQUESTS = """
  def requests("set_probe_employee_count", _) do
    %{success: %{employee_count: 0}, rejection: %{},
      refusals: %{"valid_company_employee_count" => %{employee_count: -1}}}
  end
"""


def prove_employee(root):
    command = "set_probe_employee_count"
    rule = "valid_company_employee_count"
    api = "scripts/declaration_api_test.exs"
    archive = subprocess.check_output(["git", "archive", "HEAD"])
    subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    d.link_dependencies(root, "test")
    (root / PROBE).write_text(EMPLOYEE)
    (root / TEST).write_text(PROBE_TEST)
    handler = root / "lib/crm/probe.ex"
    handler.write_text(EMPLOYEE_HANDLER)
    for path, content in d.registrations("HEAD", [PROBE]).items():
        (root / path).write_text(content)
    support = root / d.FIXTURE
    support.write_text(inject(support.read_text(), EMPLOYEE_REQUESTS))
    receipt = root / "counts"
    env = dict(os.environ, MIX_ENV="test", MIX_DEPS_PATH=str(Path("deps").resolve()),
               DECLARATION_COMMANDS=json.dumps([command]), DECLARATION_QUERIES="{}",
               DECLARATION_REFUSALS=json.dumps({command: [rule]}), DECLARATION_RECEIPT=str(receipt))
    d.mix(root, "ehos_contract.schema", env=env)
    files = {path: (root / path).read_text() for path in (PROBE, TEST, d.LOCK)}
    d.paths(files)
    d.isolated("HEAD", files, dict(commands=[command], invariants=[rule]),
               dict(success={command: "zero is a valid count"}, rejected={rule: "negative count refused"}))
    d.mix(root, "test", TEST, api, "--warnings-as-errors", env=env)
    expected = sorted([[command, rule], ["success", [command], []]])
    d.require(sorted(map(json.loads, receipt.read_text().splitlines())) == expected, "wrong employee receipts")
    for bound, status, missing in [("-1", "expected response with status 422, got: 200", [command, rule]), ("1", "left:  422", ["success", [command], []])]:
        receipt.unlink()
        handler.write_text(EMPLOYEE_HANDLER.replace("n < 0", "n < " + bound))
        result = subprocess.run(["mise", "exec", "--", "mix", "test", api], cwd=root, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        d.require(result.returncode and status in result.stdout
                  and list(map(json.loads, receipt.read_text().splitlines())) == [r for r in expected if r != missing],
                  "missed employee boundary mutation: " + result.stdout[-1500:])
    print("Verified -1 named 422 without append, zero 200 with append and both boundary mutations", flush=True)


INDUSTRIES = """
defmodule Crm.Contracts.Probe do
  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.probe"

  aggregate :probe, "Retained industries" do
    identity(:probe_id)
    state do
      field(:retained, :integer, default: 0)
    end
    invariant(:bounded_industry_count, "Retain up to 1000 industries including archived entries")
    command :add_industries, "Add industries", by: :member, emits: :industries_added,
      rejects: :bounded_industry_count do
      field(:active, {:list, :string})
      field(:archived, {:list, :string})
    end
    event :industries_added, "Industries added" do
      field(:active, {:list, :string})
      field(:archived, {:list, :string})
    end
  end

  scenario "the next addition exceeds the retained limit" do
    given(:industries_added, %{probe_id: "singleton", active: ACTIVE_NAMES, archived: ["archive"]})
    command(:add_industries, %{probe_id: "singleton", active: ["next"], archived: []})
    rejected(:bounded_industry_count)
  end

  scenario "add the first industry" do
    command(:add_industries, %{probe_id: "singleton", active: ["first"], archived: []})
    expect(:industries_added, %{probe_id: "singleton", active: ["first"], archived: []})
  end
end
""".replace("ACTIVE_NAMES", json.dumps(list(map(str, range(1, 1000)))))

INDUSTRY_HANDLER = """
defmodule Crm.Probe do
  use Crm.Contracts.Probe, aggregate: :probe

  @impl true
  def add_industries(c, state) do
    if state.retained + length(c.active) + length(c.archived) > 1000,
      do: reject(:bounded_industry_count),
      else: emit(%IndustriesAdded{probe_id: c.probe_id, active: c.active, archived: c.archived})
  end

  @impl true
  def evolve(s, e), do: %{s | retained: s.retained + length(e.active) + length(e.archived)}
end
"""

INDUSTRY_REQUESTS = """
  def requests("add_industries", token), do: industries(token, 999)
"""
INDUSTRY_SETUP = """
  def refusal("add_industries", "bounded_industry_count", token), do: industries(token, 1000)


  defp industries(token, count) do
    seed = %{probe_id: "singleton", active: Enum.map(1..(count - 1), &to_string/1), archived: ["archive"]}
    before = Crm.Repo.aggregate("ehos_contract_events", :count)
    accepted(command(token, "crm.add_industries", seed, Ecto.UUID.generate()))
    true = Crm.Repo.aggregate("ehos_contract_events", :count) == before + 1
    request = %{probe_id: "singleton", active: ["next"], archived: []}
    %{success: request, rejection: %{}, refusals: %{"bounded_industry_count" => request}}
  end
end
"""


def prove_limit(root):
    archive = subprocess.check_output(["git", "archive", "HEAD"])
    subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    d.link_dependencies(root, "test")
    (root / PROBE).write_text(INDUSTRIES)
    (root / "lib/crm/probe.ex").write_text(INDUSTRY_HANDLER)
    for path, content in d.registrations("HEAD", [PROBE]).items():
        (root / path).write_text(content)
    support = root / d.FIXTURE
    catchall = "  def refusal(name, _, token), do: requests(name, token)"
    refusal, helper = INDUSTRY_SETUP.split("  defp industries", 1)
    fixture = inject(support.read_text(), INDUSTRY_REQUESTS).replace(catchall, refusal + catchall)
    fixture = fixture.rsplit("end", 1)[0] + "  defp industries" + helper
    api = "scripts/declaration_api_test.exs"
    (root / api).write_bytes(Path(api).read_bytes())
    env = dict(os.environ, MIX_ENV="test", MIX_DEPS_PATH=str(Path("deps").resolve()),
               DECLARATION_COMMANDS='["add_industries"]', DECLARATION_QUERIES="{}",
               DECLARATION_REFUSALS='{"add_industries":["bounded_industry_count"]}')
    # A full singleton cannot also accept the same addition, even in a new transaction.
    support.write_text(fixture.replace("industries(token, 999)", "industries(token, 1000)"))
    result = subprocess.run(["mise", "exec", "--", "mix", "test", api], cwd=root,
                            env=dict(env, DECLARATION_RECEIPT=str(root / "failed")),
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    d.require(result.returncode and "left:  422" in result.stdout and "right: 200" in result.stdout,
              "expected full singleton failure: " + result.stdout[-1500:])
    support.write_text(fixture)
    receipt = root / "limit"
    d.mix(root, "test", api, "--warnings-as-errors", env=dict(env, DECLARATION_RECEIPT=str(receipt)))
    d.require(sorted(receipt.read_text().splitlines()) ==
              ['["add_industries","bounded_industry_count"]', '["success",["add_industries"],[]]'], "missing limit evidence")
    print("Verified 999 + 1 and independent 1000 + 1 refusal, including archived industry", flush=True)


TASK_CASES = dict(
    success={"create_task": "create a calendar deadline", "edit_task": "edit an instant deadline"},
    rejected={cmd: {"valid_task_deadline": cmd + " refuses noon as a day"}
              for cmd in ("create_task", "edit_task")})


def task_source(source):
    due = "field(:due_at, :timestamp, optional: true)"
    kind = "field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)"
    source = source.replace(due, due + "\n      " + kind)
    source = source.replace('    command :create_task,', '''    invariant(:valid_task_deadline, "A day uses midnight UTC and a kind requires a time")

    command :create_task,''').replace("emits: :created do", "emits: :created, rejects: :valid_task_deadline do")
    source = source.replace("rejects: :only_an_active_task,",
                            "rejects: [:only_an_active_task, :valid_task_deadline],", 1)
    source = source.rsplit("end", 1)[0]
    for cmd, title in TASK_CASES["success"].items():
        create = cmd == "create_task"
        given = "" if create else '    given(:created, %{title: "Friday", status: :todo})\n'
        event = "created" if create else "edited"
        data = ('%{due_at: "2026-12-18T00:00:00Z", due_kind: :calendar_day}' if create else
                '%{due_at: "2026-12-18T14:30:00Z", due_kind: :instant}')
        source += f'''
  scenario "{title}" do
{given}    command(:{cmd}, {data})
    expect(:{event}, {data})
  end

  scenario "{cmd} refuses noon as a day" do
{given}    command(:{cmd}, %{{due_at: "2026-12-18T12:00:00Z", due_kind: :calendar_day}})
    rejected(:valid_task_deadline)
  end
'''
    return source + "end\n"


def task_probe_handlers():
    # Synthetic handlers live only in the archive and are installed after authorization.
    handler = Path("lib/crm/tasks/task.ex")
    source = handler.read_text()
    for name in TASK_CASES["success"]:
        marker = "  def " + name + "("
        source = source.replace(marker, f'''  def {name}(%{{due_kind: kind, due_at: nil}}, _) when not is_nil(kind),
    do: reject(:valid_task_deadline)

  def {name}(%{{due_kind: :calendar_day, due_at: time}}, _)
      when time.hour != 0 or time.minute != 0 or time.second != 0,
    do: reject(:valid_task_deadline)

''' + marker, 1)
    handler.write_text(source.replace("due_at: command.due_at", "due_kind: command.due_kind, due_at: command.due_at"))
    table = Path("lib/crm/tasks/tasks_table.ex")
    table.write_text(table.read_text().replace(":body, :due_at", ":body, :due_kind, :due_at"))
    d.mix(".", "format", handler, table)


def example_history(base, kind):
    """Only for synthetic disposable repositories. References do not represent approvals."""
    from contract_gate import V2, proposal_digest

    task = kind == "tasks"
    follow = kind == "revision"
    unit = "task" if task else "note"
    issue = {"tasks": "GRO-90", "notes": "GRO-901", "revision": "GRO-902"}[kind]
    key = unit + "_id"
    identity = {key: {"$identity": key}}
    command = "change_task_status" if task else "edit_note"
    event = "status_changed" if task else "edited"
    marker = "status_event_id" if task else "revision_id" if follow else "edit_event_id"
    field = "expected_" + marker
    stale = "current_task_status" if task else "current_revision" if follow else "current_edit"
    rules = {stale: "The expected event is current"}
    state = {marker: "id"}
    if task:
        rules["reopen_to_prior_status"] = "Reopen to the prior open status"
        state["last_open_status"] = "task_status"

    def step(event, **data):
        return dict(event=event, data=data)

    def call(command, **params):
        return dict(command=command, input=params)

    def atom(value):
        return {"$atom": value}

    if task:
        given = [step("created", status=atom("in_progress")), step(event, status=atom("done"))]
        setup = [call("create_task", status="in_progress", assignee_id="ben",
                      due_at="2026-12-18T00:00:00Z", due_kind="calendar_day"),
                 call("link_task", **identity, opportunity_id="renewal"),
                 call(command, **identity, status="done")]
        params, changed = dict(status="in_progress"), dict(status="todo")
        scenario = dict(status=atom("in_progress"))
        history = dict(events=[step("created", status="in_progress"), step(event, status="done"),
                               step(event, status="todo"), step(event, status="done")],
                       state=dict(progress="done", last_open_status="todo", status_event_id={"$event": 3}))
    else:
        given = [step("created", title="First"), step(event, title="Second")]
        setup = [call("create_note", title="First"), call(command, **identity, title="Second")]
        params, changed = dict(title="Third", body=dict(markdown="Body", tiptap=None)), dict(title="Fourth")
        scenario = dict(title="Third")
        history = dict(events=given, state={marker: {"$event": 1}})
    request = {**identity, **params, field: {"$event": len(setup)-1}}
    examples = [dict(title="Verified " + marker, given=given, input=scenario,
                     expect=[step(event, **scenario)], rejected=None,
                     runtime=dict(setup=setup, input=request, reads=[], event=event,
                                  payload={**identity, **params}, changed={**request, **changed}))]
    stale_setup = setup
    if task:
        stale_setup = setup + [call(command, **identity, status="in_progress"),
                               call(command, **identity, status="done")]
    examples.append(dict(title="Refuse " + stale, given=given, input={**scenario, field: "old"},
                         expect=[], rejected=stale, runtime=dict(setup=stale_setup, reads=[],
                         input={**request, field: {"$event": 2 if task else 0}})))
    if task:
        examples.append(dict(title="Refuse wrong reopen", given=given, input=dict(status=atom("todo")),
                             expect=[], rejected="reopen_to_prior_status",
                             runtime=dict(setup=setup, reads=[], input={**identity, **changed})))
    delta = dict(contract="crm." + unit + "s", source=f"lib/crm/contracts/{unit}s.ex", aggregate=unit,
                 command=command, fields={field: "id"}, state=state, rules=rules, examples=examples, history=history)
    ref = f"https://linear.app/empoweredhouse/issue/{issue}#comment-00000000-0000-4000-8000-00000000000"
    spec = dict(stage="specify", outcome="pass", proposal="Disposable " + marker, mode=V2,
                replay="Fold prior events in order without revalidation", commands=[], invariants=list(rules),
                revision=1, reference=ref+"1", delta=delta)
    owner = dict(stage="owner", outcome="pass", owner="Karol Wojtaszek", human=ref+"2",
                 proposal=spec["proposal"], proposalDigest=proposal_digest(spec, issue, "B1", base))
    return dict(flow="issue", milestone="B1", branch="milestone/b1", issue=issue, events=[
        dict(stage="prepare", outcome="pass", claims=["synthetic"], blockers=[], brief="Disposable only"),
        dict(stage="impact", outcome="change", changes=["command_fields", "invariant"], base=base,
             assessment="synthetic fixture"), spec, owner])


def example_source(source, delta):
    def literal(value):
        if isinstance(value, dict):
            if "$atom" in value:
                return ":" + value["$atom"]
            return "%{" + ", ".join(k + ": " + literal(v) for k, v in value.items()) + "}"
        return json.dumps(value)

    def fields(group):
        return "".join(f"      field(:{k}, :{v}, optional: true)\n" for k, v in delta[group].items())

    source = source.replace("    state do\n", "    state do\n" + fields("state"), 1)
    start = source.index("    command :" + delta["command"] + ",")
    end = source.index("    end", start)
    cmd = source[start:end]
    prior = cmd.split("rejects: ", 1)[1].split(",\n", 1)[0]
    rules = ", ".join(":" + k for k in delta["rules"])
    cmd = cmd.replace("rejects: " + prior, "rejects: [" + prior.strip("[]") + ", " + rules + "]", 1)
    invariants = "".join(f'    invariant(:{k}, "{v}")\n' for k, v in delta["rules"].items())
    source = (source[:start] + invariants + cmd + fields("fields") + source[end:]).rsplit("end", 1)[0]
    for example in delta["examples"]:
        source += f'  scenario "{example["title"]}" do\n'
        for step in example["given"]:
            source += f'    given(:{step["event"]}, {literal(step["data"])})\n'
        source += f'    command(:{delta["command"]}, {literal(example["input"])})\n'
        for step in example["expect"]:
            source += f'    expect(:{step["event"]}, {literal(step["data"])})\n'
        if example["rejected"]:
            source += f'    rejected(:{example["rejected"]})\n'
        source += "  end\n"
    return source + "end\n"


def task_compatibility():
    path = Path("_build/task_compatibility_test.exs")
    path.write_text('''
defmodule DisposableTaskCompatibilityTest do
  use CrmWeb.ApiCase
  import Ecto.Query
  alias Crm.Tasks.Deadline
  alias EhosContract.Event

  test "reopen retains Friday, Ben and the renewal across reconnect and refusal" do
    token = member("anna")
    friday = "2026-12-18T00:00:00Z"

    id =
      create(
        token,
        "crm.create_task",
        %{assignee_id: "ben", status: "in_progress", due_kind: "calendar_day", due_at: friday},
        "task_id"
      )

    accepted(
      command(
        token,
        "crm.link_task",
        %{task_id: id, opportunity_id: "renewal"},
        Ecto.UUID.generate()
      )
    )

    before = detail(token, id)
    accepted(move(token, id, "done"))
    completed = detail(token, id)
    assert completed["status"] == "done"
    history = events()
    assert length(history) == 3
    assert List.last(history).actor == "actor:anna"
    assert detail(member("anna"), id) == completed

    assert json_response(move(token, id, "todo"), 422) == %{
             "rejected" => "reopen_to_prior_status"
           }

    assert detail(token, id) == completed
    assert events() == history
    accepted(move(token, id, "in_progress"))
    reopened = detail(token, id)
    assert Map.delete(reopened, "changed_at") == Map.delete(before, "changed_at")
    assert reopened["assignee_id"] == "ben"
    assert reopened["opportunity_ids"] == ["renewal"]
    assert reopened["due_kind"] == "calendar_day"
    assert [^reopened] = rows(query(token, "crm.list_tasks", %{status: "in_progress"}))
    assert {:ok, at, _} = DateTime.from_iso8601(reopened["due_at"])
    assert DateTime.compare(at, ~U[2026-12-18 00:00:00Z]) == :eq

    assert Deadline.classify(
             %{due_kind: :calendar_day, due_at: at, status: :in_progress},
             Deadline.window(~U[2026-12-19 10:00:00Z])
           ) == :overdue

    assert Enum.drop(events(), -1) == history
    assert List.last(events()).actor == "actor:anna"
  end

  test "created done falls back to to do for callers without a marker" do
    token = member("anna")
    id = create(token, "crm.create_task", %{status: "done"}, "task_id")

    assert json_response(move(token, id, "in_progress"), 422) == %{
             "rejected" => "reopen_to_prior_status"
           }

    assert length(events()) == 1
    accepted(move(token, id, "todo"))
    assert detail(token, id)["status"] == "todo"
    assert length(events()) == 2
  end

  defp detail(token, id), do: row(query(token, "crm.find_task", %{task_id: id}))
  defp events, do: Crm.Repo.all(from(e in Event, order_by: e.position))

  defp move(token, id, status),
    do:
      command(
        token,
        "crm.change_task_status",
        %{task_id: id, status: status},
        Ecto.UUID.generate()
      )
end
''')
    d.mix(".", "test", path, "--warnings-as-errors")
    print("Verified Saturday reopen, actor, assignment, deadline, link, reconnect and fallback", flush=True)


def example_handler(kind, delta):
    unit, cmd = delta["aggregate"], delta["command"]
    handler = Path(f"lib/crm/{unit}s/{unit}.ex")
    source = handler.read_text()
    marker = next(iter(delta["state"]))
    stale = next(iter(delta["rules"]))
    guard = f"""  def {cmd}(%{{expected_{marker}: expected}}, %{{{marker}: current}})
      when not is_nil(expected) and current != expected,
      do: reject(:{stale})

"""
    if kind == "tasks":
        guard += """  def change_task_status(%{status: status}, %{progress: :done, last_open_status: prior})
      when status != :done and
        ((is_nil(prior) and status != :todo) or (not is_nil(prior) and status != prior)),
      do: reject(:reopen_to_prior_status)

"""
        start = source.index("  def evolve(state, %Created")
        end = source.index("  def evolve(state, %Linked")
        source = source[:start] + """  def evolve(state, %{__struct__: type, status: status, __meta__: meta})
      when type in [Created, StatusChanged] do
    prior = if status == :done, do: state.last_open_status, else: status
    %{state | progress: status, last_open_status: prior, status_event_id: meta.id}
  end
""" + source[end:]
    elif kind == "notes":
        source = source.replace("  def evolve(state, %Linked", """  def evolve(state, %{__struct__: type, __meta__: meta}) when type in [Created, Edited],
    do: %{state | edit_event_id: meta.id}

  def evolve(state, %Linked""")
    else:
        source = source.replace("edit_event_id: meta.id", "edit_event_id: meta.id, revision_id: meta.id")
    signature = "  def " + cmd + "("
    handler.write_text(source.replace(signature, guard + signature, 1))
    d.mix(".", "format", handler)


def example_repo(root):
    archive = subprocess.check_output(["git", "archive", "HEAD"])
    subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    for name in ("declaration_api_test.exs", "declaration_model.exs"):
        (root / "scripts" / name).write_bytes((d.ROOT / name).read_bytes())
    for environment in ("dev", "test"):
        d.link_dependencies(root, environment)
    (root / "deps").symlink_to(Path(os.getenv("MIX_DEPS_PATH", "deps")).resolve())


def prove_aggregate(root, kinds):
    from contract_gate import mappings
    example_repo(root)
    with chdir(root):
        d.git("init", "-q")
        with Path(".git/info/exclude").open("a") as exclude:
            exclude.write("\n/deps\n")
        base = snapshot()
        records = []
        for kind in kinds:
            record = example_history(base, kind)
            events = record["events"]
            spec, owner = events[-2:]
            delta = spec["delta"]
            path = Path(delta["source"])
            path.write_text(example_source(path.read_text(), delta))
            d.mix(".", "format", path)
            package = Path("_build/aggregate-files.json")
            package.write_text(json.dumps({str(path): path.read_text()}))
            result = subprocess.run(["mise", "exec", "--", "mix", "test",
                                     f"test/crm/contracts/{path.stem}_test.exs"],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            failures = [e["title"] for e in delta["examples"] if e["rejected"]]
            d.require(result.returncode and all("test scenario: " + title in result.stdout for title in failures),
                      "old handlers should fail " + str(failures) + result.stdout[-1800:])
            print("Verified old handler failures:", kind, failures, flush=True)
            d.git("restore", "--", str(path))

            def cli(action, *args, refused=None):
                result = subprocess.run([sys.executable, "-B", d.ROOT / "factory.py", action, *args],
                                        input=json.dumps(record), text=True, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE if refused else None)
                if refused:
                    d.require(result.returncode and refused in result.stderr, "expected " + refused)
                    print("Refused:", refused, flush=True)
                    return
                result.check_returncode()
                return json.loads(result.stdout)

            def add(stage, outcome="pass", **data):
                events.append(dict(stage=stage, outcome=outcome, **data))

            package = cli("package", "--files", package)
            add("scenarios", session="author", proposal=spec["proposal"], sha=base,
                patch=package["patch"], proposalDigest=owner["proposalDigest"], **mappings(delta))
            proof = cli("declare")
            add("validate", **proof)
            proof.pop("checks")
            add("contract_review", session="reviewer", proposal=spec["proposal"], findings="synthetic",
                impactLog=fixture_impact(base, "contract_review"), **proof)
            owner["proposalDigest"] = "0"*64
            cli("authorize", refused="stale proposal")
            owner["proposalDigest"] = proof["proposalDigest"]
            d.require(cli("authorize")["authorized"], "missing authorization")
            cli("apply")
            example_handler(kind, delta)
            if kind == "tasks":
                task_compatibility()
            d.git("add", "-A")
            fixture = Path(d.FIXTURE)
            fixture.write_text(fixture.read_text() + "\n")
            d.git("add", d.FIXTURE)
            cli("seal", refused="unexpected fixture change")
            d.git("restore", "--staged", "--worktree", "--", d.FIXTURE)
            tree = cli("seal")["checkedTree"]
            d.require(tree == d.git("write-tree"), "wrong checked tree")
            cli("seal", refused="already sealed")
            candidate = snapshot()
            add("build", session="builder", tests="synthetic", sha=candidate, contractBase=base)
            d.require(cli("next")["stage"] == "review", "missing committed verification")
            if kind != "revision":
                # Exercise a separate rejected review branch without presenting it as final approval.
                add("review", "fail", session="challenge", findings="synthetic retry", sha=candidate,
                    impactLog=fixture_impact(candidate, "retry"))
                cli("seal", refused="authorized")
                d.require(cli("authorize")["candidate"] == candidate, "missing fresh retry authorization")
                events.pop()
            add("review", session="review", findings="synthetic", sha=candidate,
                fixtureReview="synthetic", impactLog=fixture_impact(candidate, "review"))
            add("playtest", session="tester", results="synthetic", sha=candidate)
            records.append(record)
            base = candidate
            print("Verified staged and committed aggregate:", kind, flush=True)
        replay(records, base)
        print("Verified cumulative aggregate replay:", kinds, flush=True)


def prove_tasks(root):
    from contract_gate import TASK_PROPOSAL, TASK_RULE

    base = "7484fd6b46037129a81e2a35f2d0635ec1c3793c"
    for suffix, pin in {"^{tree}": "1ba52760466aca421b1149dbb6ca52774a2a7043",
                        ":" + d.TASKS: "f49d091dac563929f4d0b1000c611ddca1250505",
                        ":" + d.LOCK: "0aa627c23040d0353e40ce85c9cccf1a40e0b9fd"}.items():
        d.require(d.git("rev-parse", base + suffix) == pin, "wrong historical deadline archive")
    archive = subprocess.check_output(["git", "archive", base])
    subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    for name in ("scripts/declaration_api_test.exs", d.FIXTURE):
        (root / name).write_bytes(Path(name).read_bytes())
    for environment in ("dev", "test"):
        d.link_dependencies(root, environment)
    (root / "deps").symlink_to(Path(os.getenv("MIX_DEPS_PATH", "deps")).resolve())
    with chdir(root):
        d.git("init", "-q")
        with Path(".git/info/exclude").open("a") as exclude:
            exclude.write("\n/deps\n")
        base = snapshot()
        contract = Path(d.TASKS)
        contract.write_text(task_source(contract.read_text()))
        d.mix(".", "format", contract)
        d.mix(".", "ehos_contract.schema")
        files = {path: Path(path).read_text() for path in (d.TASKS, d.LOCK)}
        result = subprocess.run(["mise", "exec", "--", "mix", "test", "test/crm/contracts/tasks_test.exs"],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        d.require(result.returncode and all("test scenario: " + cmd + " refuses noon" in result.stdout
                                           for cmd in TASK_CASES["success"]), "old handlers should fail both refusals")
        print("Verified both old task handlers fail the new scenarios", flush=True)
        d.git("restore", "--", *files)
        package = Path("_build/task-files.json")
        package.write_text(json.dumps(files))
        record = dict(flow="issue", milestone="B2", branch="milestone/b2", issue="GRO-80", events=[])
        events = record["events"]

        def add(stage, outcome="pass", **fields):
            events.append(dict(stage=stage, outcome=outcome, **fields))

        def cli(action, *args):
            return json.loads(subprocess.check_output([sys.executable, "-B", d.ROOT / "factory.py", action, *args],
                                                     text=True, input=json.dumps(record)))

        add("prepare", claims=["fixture"], blockers=[], brief="fixture")
        add("impact", "change", changes=["command_fields", "event", "read_model", "invariant"],
            base=base, assessment="task probe")
        add("specify", proposal=TASK_PROPOSAL, replay="additive", mode="existing_command",
            commands=[], changedCommands=list(TASK_CASES["success"]), invariants=[TASK_RULE])
        add("owner", proposal=TASK_PROPOSAL, owner="Karol Wojtaszek", human="synthetic only")
        package = cli("package", "--files", package)
        d.require(not package["registration"], "task registration changed")
        add("scenarios", session="author", proposal=TASK_PROPOSAL, sha=base, patch=package["patch"], **TASK_CASES)
        proof = cli("declare")
        add("validate", **proof)
        proof.pop("checks")
        add("contract_review", session="reviewer", proposal=TASK_PROPOSAL, findings="synthetic",
            impactLog=fixture_impact(base, "contract_review"), **proof)
        d.require(cli("authorize")["authorized"], "not authorized")
        cli("apply")
        task_probe_handlers()
        d.git("add", "-A")
        tree = cli("seal")["checkedTree"]
        d.require(tree == d.git("write-tree"), "seal mismatch")
        print("Verified both task declarations, named refusals, retry, historical replay and seal", flush=True)


if __name__ == "__main__":
    d.CACHE.mkdir(parents=True, exist_ok=True)
    for kinds in (["tasks"], ["notes", "revision"]):
        with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
            prove_aggregate(Path(folder), kinds)
    with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
        prove_tasks(Path(folder))
    with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
        prove_employee(Path(folder))
    with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
        prove_limit(Path(folder))
    with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
        prove(Path(folder))

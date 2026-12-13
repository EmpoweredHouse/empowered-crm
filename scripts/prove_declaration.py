"""Run disposable GRO-248 regression fixtures against the worker's real locked engine."""
from contextlib import chdir
import json
import os
from pathlib import Path
import subprocess
import tempfile

import declarations as d

COMPANIES = "lib/crm/contracts/companies.ex"
PROBE = "lib/crm/contracts/probe.ex"
TEST = "test/crm/contracts/probe_test.exs"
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


def existing(source, name="probe_owner"):
    start = source.index("    command :assign_account_owner")
    end = source.index("    command(:delete_company")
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
    wrapper = (root / "test/crm/contracts/companies_test.exs").read_text().replace("Companies", "Probe")
    (root / TEST).write_text(wrapper)
    check("test", TEST, failure="no module implements aggregate :probe")
    check("ehos_contract.schema")
    files = {COMPANIES: existing(source), PROBE: UNIT, TEST: wrapper,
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
    fixture.write_text('''defmodule Crm.DeclarationFixtures do
  import CrmWeb.ApiCase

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
end
''')
    env.update(DECLARATION_REFUSALS=json.dumps({"probe_owner": ["owner_required"]}),
               DECLARATION_COMMANDS=json.dumps(["probe_owner"]), DECLARATION_RECEIPT=str(root / "passed"))
    company.write_text(implementation[:start] + handler.replace("command.account_owner_id", "nil")
                       + implementation[start:])
    check("test", "test/crm/contracts/companies_test.exs", failure="test scenario: a member probes")
    company.write_text(implementation[:start] + handler + implementation[start:])
    check("test", "test/crm/contracts", "--warnings-as-errors")
    check("test", api, "--warnings-as-errors")
    (root / "passed").unlink()
    good = fixture.read_text()
    fixture.write_text(good.replace('"owner_required" => %{company_id: active}', '"owner_required" => %{}'))
    check("test", api, "--warnings-as-errors", failure="invalid")
    d.require(not (root / "passed").exists(), "malformed refusal passed")
    fixture.write_text(good.replace('"owner_required" => %{company_id: active}',
                                    '"owner_required" => %{company_id: deleted}'))
    check("test", api, "--warnings-as-errors", failure="only_an_active_company")
    d.require(not (root / "passed").exists(), "wrong business refusal passed")
    fixture.write_text(good.replace("rejection: %{company_id: deleted}",
                                    'rejection: %{company_id: active, account_owner_id: "member-tim"}'))
    check("test", api, "--warnings-as-errors", failure="right: 422")
    d.require(not (root / "passed").exists(), "failed API run issued a receipt")

    fixture.write_text(good)
    successive(root, source, implementation, handler, good)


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
        support.unlink()
        Path(d.CAPABILITIES).write_bytes(subprocess.check_output(
            ["git", "-C", d.ROOT, "show", "HEAD:" + d.CAPABILITIES]))
        (Path("patch") / PROBE).unlink()
        snapshot()
        records = []
        for name in ["probe_owner", "verify_owner"]:
            base = d.git("rev-parse", "HEAD")
            spec = dict(stage="specify", commands=[name], invariants=["owner_required"] if not records else [])
            cases = dict(stage="scenarios", sha=base, success={name: "a member probes"},
                         rejected=CASES["rejected"] if not records else {})
            contract = existing(Path(COMPANIES).read_text(), name)
            if records:
                cases["success"][name] = "a member verifies"
            files = {COMPANIES: contract, d.CAPABILITIES: d.capabilities(base, spec)}
            for path, content in files.items():
                Path(path).write_text(content)
            marker = "  @impl true\n  def assign_account_owner"
            addition = handler.replace("probe_owner", name).replace("ProbeOwner", "VerifyOwner" if records else "ProbeOwner")
            company.write_text(company.read_text().replace(marker, addition + marker))
            support.write_text(fixture.replace('requests("probe_owner", token)',
                               'requests(name, token) when name in ["probe_owner", "verify_owner"]') if records else fixture)
            d.mix(".", "format", COMPANIES, company, support)
            files[COMPANIES] = Path(COMPANIES).read_text()
            cases["patch"] = d.digest(files)
            d.CACHE.mkdir(parents=True, exist_ok=True)
            (d.CACHE / (cases["patch"] + ".json")).write_text(json.dumps(files))
            model = d.isolated(base, files, spec, cases)
            prefix = {"events": [spec, {"stage": "owner"}, cases]}
            report = d.digest([prefix, model])
            records.append({"events": prefix["events"] + [
                dict(stage="contract_review", report=report), dict(stage="build", sha=snapshot())]})
            print("Synthetic addition:", name, model, flush=True)
        Path("integration.txt").write_text("Unrelated synthetic work\n")
        head = snapshot()
        try:
            d.review_chain(records[:1], head)
        except ValueError as exc:
            d.require("unreviewed" in str(exc), "unexpected chain failure")
        else:
            raise ValueError("unreviewed extension accepted")
        d.integrated(records[::-1], head)
        print("Verified both additions on combined head", flush=True)
        reject_drift()
        with Path("test/support/api_case.ex").open("a") as helper:
            helper.write("\n# unreviewed helper edit\n")
        try:
            d.integrated(records, snapshot())
        except ValueError as exc:
            d.require("unreviewed" in str(exc), "unexpected helper failure")
            print("Refused: API helper drift", flush=True)
        else:
            raise ValueError("unreviewed helper accepted")


def reject_drift():
    def compiled():
        destination = Path("_build/model.json")
        d.mix(".", "run", "--no-start", d.ROOT / "declaration_model.exs", "candidate", destination)
        return json.loads(destination.read_text())

    reviewed = compiled()
    for path, old, new in [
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


if __name__ == "__main__":
    d.CACHE.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
        prove(Path(folder))

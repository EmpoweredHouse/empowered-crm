"""Run disposable GRO-248 regression fixtures against the worker's real locked engine."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

import declarations as d

COMPANIES = "lib/crm/contracts/companies.ex"
PROBE = "lib/crm/contracts/probe.ex"
TEST = "test/crm/contracts/probe_test.exs"
SPEC = dict(commands=["add_probe", "probe_owner"], invariants=[])
CASES = dict(success={"add_probe": "a member adds a probe", "probe_owner": "a member probes"},
             rejected={})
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


def existing(source):
    start = source.index("    command :assign_account_owner")
    end = source.index("    command(:delete_company")
    new = source[start:end].replace("assign_account_owner", "probe_owner")
    return source[:start] + new + source[start:].rsplit("end", 1)[0] + '''
  scenario "a member probes" do
    given(:added, %{name: "Example"})
    command(:probe_owner, %{account_owner_id: "member-tim"})
    expect(:account_owner_assigned, %{account_owner_id: "member-tim"})
  end
end
'''


def prove(root):
    env = dict(os.environ, MIX_ENV="test",
               MIX_DEPS_PATH=str(Path(os.getenv("MIX_DEPS_PATH", "deps")).resolve()))
    for key in ("MIX_BUILD_PATH", "MIX_BUILD_ROOT"):
        env.pop(key, None)
    archive = subprocess.check_output(["git", "archive", "HEAD"])
    subprocess.run(["tar", "-xf", "-", "-C", root], input=archive, check=True)
    lib = root / "_build/test/lib"
    lib.mkdir(parents=True)
    for dep in Path("_build/test/lib").resolve().iterdir():
        if dep.name != "crm":
            (lib / dep.name).symlink_to(dep)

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
    company.write_text(implementation[:start] + handler + implementation[start:])
    (root / d.CAPABILITIES).write_text(d.capabilities("HEAD", {"commands": ["probe_owner"]}))
    fixture.write_text('''defmodule Crm.DeclarationFixtures do
  import CrmWeb.ApiCase

  def requests("probe_owner", token) do
    active = create(token, "crm.add_company", %{name: "Active"}, "company_id")
    deleted = create(token, "crm.add_company", %{name: "Deleted"}, "company_id")
    accepted(command(token, "crm.delete_company", %{company_id: deleted}, Ecto.UUID.generate()))
    %{success: %{company_id: active}, rejection: %{company_id: deleted}}
  end
end
''')
    env.update(DECLARATION_COMMANDS=json.dumps(["probe_owner"]), DECLARATION_RECEIPT=str(root / "passed"))
    company.write_text(implementation[:start] + handler.replace("command.account_owner_id", "nil")
                       + implementation[start:])
    check("test", "test/crm/contracts/companies_test.exs", failure="test scenario: a member probes")
    company.write_text(implementation[:start] + handler + implementation[start:])
    check("test", "test/crm/contracts", "--warnings-as-errors")
    check("test", api, "--warnings-as-errors")
    (root / "passed").unlink()
    fixture.write_text(fixture.read_text().replace("rejection: %{company_id: deleted}", "rejection: %{company_id: active}"))
    check("test", api, "--warnings-as-errors", failure="right: 422")
    d.require(not (root / "passed").exists(), "failed API run issued a receipt")


if __name__ == "__main__":
    d.CACHE.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=d.CACHE.resolve()) as folder:
        prove(Path(folder))

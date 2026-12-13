defmodule Crm.Contracts.AccountsTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.Accounts

  alias Crm.Contracts.Accounts
  alias EhosContract.Model

  test "only members can request last contact for a batch of companies or people" do
    assert Model.capabilities(Accounts)["crm.last_contacts"] ==
             %{kind: :query, name: :last_contacts, roles: ["crm.member"], scope: nil}

    assert %{by: [:member], reads: :last_contact_rows, returns: :many, params: params} =
             Enum.find(Model.fetch(Accounts).queries, &(&1.name == :last_contacts))

    assert Enum.map(params, &{&1.name, &1.type, &1.optional}) == [
             {:kind, {:enum, [:company, :person]}, false},
             {:record_ids, {:list, :id}, false}
           ]
  end

  test "last contact exposes only the record, optional instant and freshness without storing rows" do
    row = Enum.find(Model.fetch(Accounts).read_models, &(&1.name == :last_contact_rows))

    assert %{projects: [], fields: fields} = row
    refute Map.has_key?(row, :table)

    assert Enum.map(fields, &{&1.name, &1.type, &1.optional}) == [
             {:record_id, :id, false},
             {:last_contact_at, :timestamp, true},
             {:freshness, {:enum, [:current, :stale, :unavailable]}, false}
           ]
  end
end

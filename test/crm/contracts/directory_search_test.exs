defmodule Crm.Contracts.DirectorySearchTest do
  use Crm.DataCase, async: false

  alias Crm.Contracts.{Companies, Opportunities, People, Tasks}
  alias EhosContract.{Model, Subscription, Testing}

  test "members can request a page of company names and IDs" do
    fields = search_fields(Companies, :search_companies, :company_search_hits)

    assert fields == %{
             kind: {{:enum, [:company]}, false, nil, nil},
             id: {:id, false, nil, nil},
             label: {:string, false, nil, nil}
           }
  end

  test "a person's search label belongs to the person identified by the hit" do
    fields = search_fields(People, :search_people, :person_search_hits)

    assert fields == %{
             kind: {{:enum, [:person]}, false, nil, nil},
             id: {:id, false, :person, nil},
             label: {:string, false, nil, :id}
           }
  end

  test "members searching tasks receive only the kind, ID and title" do
    fields = search_fields(Tasks, :search_tasks, :task_search_hits)

    assert fields == %{
             kind: {{:enum, [:task]}, false, nil, nil},
             id: {:id, false, nil, nil},
             label: {:string, false, nil, nil}
           }
  end

  test "members searching opportunities receive only the kind, ID and name" do
    fields = search_fields(Opportunities, :search_opportunities, :opportunity_search_hits)

    assert fields == %{
             kind: {{:enum, [:opportunity]}, false, nil, nil},
             id: {:id, false, nil, nil},
             label: {:string, false, nil, nil}
           }
  end

  test "search hit models register without consuming events or keeping separate rows" do
    keys = [
      "crm.companies:read_model:company_search_hits",
      "crm.opportunities:read_model:opportunity_search_hits",
      "crm.people:read_model:person_search_hits",
      "crm.tasks:read_model:task_search_hits"
    ]

    assert Testing.drain(only: keys) == %{applied: 0, effects: 0, failing: []}

    registered =
      for row <- Subscription.all(Repo), row.name in keys, row.status == "running", do: row.name

    assert registered == keys
  end

  defp search_fields(contract, name, hits) do
    model = Model.fetch(contract)

    assert Model.capabilities(contract)["crm.#{name}"] ==
             %{kind: :query, name: name, roles: ["crm.member"], scope: nil}

    assert %{by: [:member], reads: ^hits, returns: :many, params: params} =
             Enum.find(model.queries, &(&1.name == name))

    assert Enum.map(params, &{&1.name, &1.type, &1.optional}) ==
             [{:term, :string, false}, {:page, :integer, true}]

    assert %{projects: [], fields: fields} =
             row = Enum.find(model.read_models, &(&1.name == hits))

    refute Map.has_key?(row, :table)

    Map.new(fields, &{&1.name, {&1.type, &1.optional, &1.subject, &1.personal}})
  end
end

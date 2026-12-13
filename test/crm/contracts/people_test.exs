defmodule Crm.Contracts.PeopleTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.People

  alias Crm.Contracts.People
  alias EhosContract.Model

  test "only members can request a filtered and sorted page of people" do
    assert Model.capabilities(People)["crm.page_people"] ==
             %{kind: :query, name: :page_people, roles: ["crm.member"], scope: nil}

    assert %{by: [:member], reads: :people, returns: :many, params: params} =
             Enum.find(Model.fetch(People).queries, &(&1.name == :page_people))

    assert Enum.map(params, &{&1.name, &1.type, &1.optional}) == [
             {:page, :integer, true},
             {:page_size, :integer, true},
             {:sort, {:enum, [:surname, :name, :email, :company, :job, :added]}, true},
             {:dir, {:enum, [:asc, :desc]}, true},
             {:in_trash, :boolean, true},
             {:filter, :string, true},
             {:q, :string, true}
           ]
  end
end

defmodule Crm.Contracts.OpportunitiesTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.Opportunities

  alias Crm.Contracts.Opportunities
  alias EhosContract.Model

  test "only members can page through opportunities naming a person as point of contact" do
    assert Model.capabilities(Opportunities)["crm.opportunities_of_person"] ==
             %{kind: :query, name: :opportunities_of_person, roles: ["crm.member"], scope: nil}

    assert %{by: [:member], reads: :person_opportunity_rows, returns: :many, params: params} =
             Enum.find(Model.fetch(Opportunities).queries, &(&1.name == :opportunities_of_person))

    assert Enum.map(params, &{&1.name, &1.type, &1[:refers_to], &1.optional}) == [
             {:person_id, :id, :person, false},
             {:page, :integer, nil, true}
           ]
  end

  test "a person's opportunities expose only ID, optional name and stage without storing rows" do
    row =
      Enum.find(Model.fetch(Opportunities).read_models, &(&1.name == :person_opportunity_rows))

    assert %{projects: [], fields: fields} = row
    refute Map.has_key?(row, :table)

    assert Enum.map(fields, &{&1.name, &1.type, &1[:refers_to], &1.optional}) == [
             {:opportunity_id, :id, :opportunity, false},
             {:name, :string, nil, true},
             {:stage, :opportunity_stage, nil, false}
           ]
  end
end

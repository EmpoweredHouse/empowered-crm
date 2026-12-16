defmodule Crm.Contracts.CompaniesTest do
  use EhosContract.ScenarioCase, contract: Crm.Contracts.Companies

  alias Crm.Contracts.Companies
  alias EhosContract.Model

  test "only members can request a filtered and sorted page of companies" do
    assert Model.capabilities(Companies)["crm.page_companies"] ==
             %{kind: :query, name: :page_companies, roles: ["crm.member"], scope: nil}

    assert %{by: [:member], reads: :company_directory_rows, returns: :many, params: params} =
             Enum.find(Model.fetch(Companies).queries, &(&1.name == :page_companies))

    assert Enum.map(params, &{&1.name, &1.type, &1.optional}) == [
             {:page, :integer, true},
             {:page_size, :integer, true},
             {:sort, {:enum, [:name, :domain, :owner, :added]}, true},
             {:dir, {:enum, [:asc, :desc]}, true},
             {:in_trash, :boolean, true},
             {:filter, :string, true},
             {:q, :string, true}
           ]
  end

  test "company pages expose only directory fields without storing a second copy" do
    row = Enum.find(Model.fetch(Companies).read_models, &(&1.name == :company_directory_rows))

    assert %{projects: [], fields: fields} = row
    refute Map.has_key?(row, :table)

    assert Map.new(fields, &{&1.name, {&1.type, &1.optional, &1[:refers_to]}}) == %{
             company_id: {:id, false, :company},
             name: {:string, true, nil},
             domain_name: {:links, true, nil},
             annual_revenue: {:money, true, nil},
             account_owner_id: {:id, true, :workspace_member},
             added_at: {:timestamp, false, nil}
           }
  end
end

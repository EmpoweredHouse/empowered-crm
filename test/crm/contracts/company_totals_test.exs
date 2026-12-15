defmodule Crm.Contracts.CompanyTotalsTest do
  use ExUnit.Case, async: true

  alias Crm.Contracts.{Bookings, Companies}
  alias EhosContract.Model

  test "directory totals expose revenue coverage and native amounts without order data" do
    assert_summary(Companies, :company_directory_totals, :company_directory_summary, %{
      known_revenue_count: {:integer, false, nil},
      unknown_revenue_count: {:integer, false, nil},
      revenue_by_currency: {{:list, :money}, false, nil},
      overflow_currencies: {{:list, :currency_code}, false, nil}
    })
  end

  test "ABV totals have their own grant, coverage, native subtotals and reporting result" do
    assert_summary(Bookings, :company_abv_totals, :company_abv_summary, %{
      known_count: {:integer, false, nil},
      unknown_count: {:integer, false, nil},
      incomplete_count: {:integer, false, nil},
      source_by_currency: {{:list, :money}, false, nil},
      source_incomplete: {:boolean, false, nil},
      state: {{:enum, [:known, :unknown, :incomplete]}, false, nil},
      as_of: {:date, false, nil},
      currency_code: {:currency_code, true, nil},
      known_subtotal_micros: {:integer, true, nil},
      total_micros: {:integer, true, nil},
      publication_date: {:date, true, nil},
      delayed: {:boolean, false, nil},
      refresh_failed: {:boolean, false, nil}
    })
  end

  defp assert_summary(contract, name, model, measures) do
    assert Model.capabilities(contract)["crm.#{name}"] ==
             %{kind: :query, name: name, roles: ["crm.member"], scope: nil}

    declarations = Model.fetch(contract)

    assert %{by: [:member], reads: ^model, returns: :many, params: params} =
             Enum.find(declarations.queries, &(&1.name == name))

    assert Enum.map(params, &{&1.name, &1.type, &1.optional}) == [
             {:q, :string, true},
             {:filter, :string, true},
             {:in_trash, :boolean, true},
             {:group_by, {:enum, [:owner, :icp, :industry_id]}, true}
           ]

    row = Enum.find(declarations.read_models, &(&1.name == model))
    assert %{projects: [], fields: fields} = row
    refute Map.has_key?(row, :table)

    dimensions = %{
      dimension: {{:enum, [:footer, :owner, :icp, :industry_id]}, false, nil},
      account_owner_id: {:id, true, :workspace_member},
      icp: {:boolean, true, nil},
      industry_id: {:id, true, nil},
      company_count: {:integer, false, nil}
    }

    assert Map.new(fields, &{&1.name, {&1.type, &1.optional, &1[:refers_to]}}) ==
             Map.merge(dimensions, measures)
  end
end

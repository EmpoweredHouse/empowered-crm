defmodule Crm.Contracts.MetricExplanationsTest do
  use ExUnit.Case, async: true

  alias Crm.Contracts.{Bookings, Companies, Opportunities}
  alias EhosContract.Model

  @company {:company_id, :id, :company, false}
  @opportunity {:opportunity_id, :id, :opportunity, false}
  @metric {:metric_id, :id, :metric, false}
  @surface {:surface, {:enum, [:detail, :table]}, nil, false}
  @view {:view_id, :id, :workspace_directory_view, true}
  @reference {:reference, :string, nil, true}

  test "a member can request a page of evidence for one company's ABV independently of totals" do
    assert_explanation(
      Bookings,
      :explain_company_abv,
      :company_abv_explanation,
      [@company, @surface, @view, @reference, {:cursor, :string, nil, true}],
      [
        {:state, {:enum, [:known, :unknown, :incomplete]}, nil, false},
        {:rule_version, :integer, nil, false},
        {:lines_json, :string, nil, false},
        {:reporting_revision, :integer, nil, false},
        {:policy_version, :integer, nil, true},
        {:currency_code, :currency_code, nil, true},
        {:total_micros, :integer, nil, true},
        {:observation_id, :id, :ecb_observation, true},
        {:format_version, :integer, nil, true},
        {:digest, :string, nil, true},
        {:publication_date, :date, nil, true},
        {:delayed, :boolean, nil, false},
        {:refresh_failed, :boolean, nil, false},
        {:next_cursor, :string, nil, true}
      ]
    )
  end

  test "company formula evidence supports detail and a shared table column" do
    assert_explanation(
      Companies,
      :explain_company_metric,
      :company_metric_explanation,
      [@company, @metric, @surface, @view, @reference],
      formula_fields()
    )
  end

  test "opportunity formula evidence is limited to detail including preview" do
    assert_explanation(
      Opportunities,
      :explain_opportunity_metric,
      :opportunity_metric_explanation,
      [@opportunity, @metric, {:surface, {:enum, [:detail]}, nil, false}, @reference],
      formula_fields()
    )
  end

  defp formula_fields do
    [
      {:state, {:enum, [:known, :unknown, :calculation_error]}, nil, false},
      {:expression_version, :integer, nil, false},
      {:evaluator_version, :integer, nil, false},
      {:unit, :string, nil, false},
      {:value, :string, nil, true},
      {:inputs_json, :string, nil, false},
      {:steps_json, :string, nil, false}
    ]
  end

  defp assert_explanation(contract, name, model, [record | _] = inputs, evidence) do
    assert Model.capabilities(contract)["crm.#{name}"] ==
             %{kind: :query, name: name, roles: ["crm.member"], scope: nil}

    declarations = Model.fetch(contract)

    assert %{by: [:member], reads: ^model, returns: :one, params: params} =
             Enum.find(declarations.queries, &(&1.name == name))

    assert shape(params) == inputs

    row = Enum.find(declarations.read_models, &(&1.name == model))
    assert %{projects: [], fields: fields} = row
    refute Map.has_key?(row, :table)

    assert shape(fields) ==
             [
               record,
               @metric,
               {:metric_version, :integer, nil, false},
               {:metric_revision, :integer, nil, false},
               {:effective_date, :date, nil, false},
               {:as_of, :timestamp, nil, false}
             ] ++
               evidence ++
               [{:reference, :string, nil, false}, {:expires_at, :timestamp, nil, false}]
  end

  defp shape(fields), do: Enum.map(fields, &{&1.name, &1.type, &1[:refers_to], &1.optional})
end

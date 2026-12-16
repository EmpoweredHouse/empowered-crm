defmodule CrmWeb.ExplanationExamples do
  @moduledoc "Synthetic reviewed calculations shared by the signed-in and browser examples."
  import CrmWeb.LiveCase

  @spec opportunity() :: {binary(), binary(), function()}
  def opportunity do
    id = given("crm.create_opportunity", %{}, :opportunity_id)

    field =
      given(
        "crm.define_custom_field",
        %{
          field_id: Ecto.UUID.generate(),
          record_kind: "opportunity",
          field_type: "number",
          key: "amount_input",
          name: "Amount input",
          read_scope: "explicit_grants",
          edit_scope: "explicit_grants",
          constraints: "{}"
        },
        :field_id
      )

    definition = %{
      key: "scenario",
      name: "Scenario",
      abbreviation: "SCN",
      meaning: "Scenario output",
      record_kind: "opportunity",
      output_type: "number",
      mode: "formula",
      read_scope: "explicit_grants",
      aggregation: "none",
      surfaces: ["detail"]
    }

    metric =
      given(
        "crm.define_metric",
        %{metric_id: Ecto.UUID.generate(), definition: definition},
        :metric_id
      )

    root = %{op: "/", args: [%{unit: "ratio", value: "1"}, %{ref: "amount"}]}

    package = %{
      format: "v1",
      evaluator: 1,
      expression_version: 1,
      unit: "ratio",
      bindings: %{amount: %{unit: "ratio", version: 1, field_id: field}},
      parameters: %{},
      expression: Jason.encode!(%{format: "v1", root: root}),
      cases: [%{date: "2026-03-01", inputs: %{amount: "2"}, expected: "0.5"}]
    }

    activate(%{
      metric_id: metric,
      version: 1,
      expected_revision: 1,
      formula_json: Jason.encode!(package)
    })

    set = fn value, n ->
      given("crm.set_opportunity_custom_value", %{
        opportunity_id: id,
        field_id: field,
        expected_field_version: 1,
        expected_lifecycle_revision: 0,
        expected_revision: n,
        value_json: Jason.encode!(%{type: "number", value: value})
      })
    end

    {id, metric, set}
  end

  @spec activate(map()) :: term()
  def activate(draft) do
    given("crm.save_metric_formula", draft)

    given("crm.activate_metric_formula", %{
      metric_id: draft.metric_id,
      version: 1,
      expected_revision: 2,
      confirmed: true,
      effective_date: "2026-12-01",
      review_digest: Crm.Metrics.Package.digest(draft.formula_json)
    })

    given("crm.set_metric_enabled", %{
      metric_id: draft.metric_id,
      expected_revision: 3,
      enabled: true
    })
  end
end

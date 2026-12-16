defmodule Crm.Explanations.Calculation do
  @moduledoc "Same-record formulas over independently verified current and historical field revisions."
  alias Crm.Explanations.History
  alias Crm.Metrics.{Formula, Package, Timeline}
  alias Crm.Metrics.Formula.Snapshot
  alias Crm.CustomFields.Versions
  @spec metric(map()) :: binary()
  def metric(p), do: p.metric_id

  @spec build(struct(), map(), map(), map(), integer(), integer(), term()) :: tuple()
  def build(actor, p, current, original, pos, high, _) do
    {kind, id, table} = target(p)
    %{deleted_at: nil} = Crm.ReadModels.get(table, id)
    true = History.ready?(kind)
    now = inputs(kind, id, current, high, true)
    pinned = inputs(kind, id, original, pos, false)

    {answer, steps} =
      Formula.explain(pinned.snapshot, now.snapshot, actor, not is_nil(p.reference))

    {state, value} = outcome(answer)
    used = for %{ref: name} <- steps, into: MapSet.new(), do: name

    shown =
      Enum.map(pinned.sources, fn source ->
        if source.name in used, do: source, else: Map.drop(source, [:value, :state, :value_at])
      end)

    fields = %{
      unit: pinned.snapshot.unit,
      evaluator_version: 1,
      expression_version: pinned.snapshot.expression_version,
      state: state,
      value: value,
      inputs_json: Jason.encode!(%{format: 1, inputs: shown}),
      steps_json:
        Jason.encode!(%{
          format: 1,
          steps: steps,
          activation_revision: pinned.activation,
          review_digest: pinned.digest
        })
    }

    {fields, nil, {original.history, pinned}, []}
  end

  defp target(%{company_id: id}), do: {:company, id, Crm.Companies.CompaniesTable.table()}

  defp target(%{opportunity_id: id}),
    do: {:opportunity, id, Crm.Opportunities.OpportunitiesTable.table()}

  defp outcome({:ok, _, v}), do: {:known, to_string(v)}
  defp outcome(v) when v in [:unknown, :calculation_error], do: {v, nil}

  defp inputs(kind, id, m, pos, current?) do
    %{"record_kind" => record_kind, "mode" => "formula", "key" => key} = m.definition
    true = record_kind == to_string(kind) and key not in ["abv", "arr"]
    f = m.fields
    saved = Timeline.package(m, f.metric_version)
    bytes = saved["formula_json"]
    digest = Package.digest(bytes)

    %{"review_digest" => ^digest, "field_ids" => fields} =
      activation = Enum.find(Enum.reverse(m.history), &Map.has_key?(&1, "field_ids"))

    true =
      activation["version"] == f.metric_version and saved["review_digest"] == digest and
        fields == Package.ids(bytes)

    {:ok, pkg} = Package.decode(bytes)
    true = pkg["parameters"] == %{}
    record = History.record(kind, id, pos)

    sources =
      for {name, b} <- Enum.sort(pkg["bindings"]),
          do: source(name, b, kind, id, record, pos, current?)

    snapshots =
      Map.new(sources, fn s ->
        {s.name,
         %{
           kind: :field,
           version: s.field_version,
           lifecycle: Snapshot.generation(record.life),
           revision: s.revision,
           state: :active,
           erased: false,
           unit: s.unit,
           value: s.value
         }}
      end)

    snapshot = %{
      metric: f.metric_id,
      version: f.metric_version,
      revision: f.metric_revision,
      scope: "explicit_grants",
      state: :active,
      kind: kind,
      record: id,
      lifecycle: Snapshot.generation(record.life),
      erased: false,
      date: DateTime.to_date(f.as_of),
      expression_version: pkg["expression_version"],
      evaluator: 1,
      expression: pkg["expression"],
      unit: pkg["unit"],
      inputs: snapshots
    }

    %{
      snapshot: snapshot,
      sources: sources,
      activation: activation["revision"],
      digest: digest,
      record_version: record.version
    }
  end

  defp source(
         name,
         %{"field_id" => field, "version" => v, "unit" => u},
         kind,
         id,
         record,
         pos,
         current?
       ) do
    events = History.stream(:custom_field, field)
    live = Versions.verified(List.last(events))
    ^live = Crm.CustomFields.definition(field)
    prefix = History.prefix(events, pos)
    definition = Versions.verified(List.last(prefix))
    binding = Versions.verified(Enum.fetch!(prefix, v - 1))

    for d <- [live, definition, binding] do
      true =
        d["record_kind"] == to_string(kind) and d["read_scope"] == "explicit_grants" and
          Crm.Metrics.Review.compatible?(d, u)
    end

    r = Crm.CustomValues.Store.evidence(kind, id, field, record, current?)
    {state, value} = decode(r, prefix)

    %{
      name: name,
      field_id: field,
      field_version: definition["version"],
      definition_at: List.last(prefix).occurred_at,
      value_at: r.at,
      binding_version: v,
      value_field_version: r.field_version,
      revision: r.revision,
      lifecycle_revision: record.life,
      value_lifecycle_revision: r.lifecycle_revision,
      unit: u,
      state: state,
      value: value
    }
  end

  defp decode(%{value: v}, _) when v in [:never, :cleared], do: {v, v}

  defp decode(r, prefix) do
    field = Versions.verified(Enum.fetch!(prefix, r.field_version - 1))
    true = Crm.CustomValues.Value.valid?(field, r.value)
    %{"value" => v} = Jason.decode!(r.value, floats: :decimals)
    {:set, scalar(v)}
  end

  defp scalar(%{"amount_micros" => n}), do: to_string(n)

  defp scalar(%Decimal{exp: e} = v) when e in -100..100,
    do: Decimal.to_string(Decimal.normalize(v), :normal)

  defp scalar(v) when is_integer(v), do: to_string(v)
  defp scalar(v) when is_boolean(v), do: v
end

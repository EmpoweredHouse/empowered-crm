defmodule Crm.Metrics.Formula.Snapshot do
  @moduledoc "Checks current evidence for a pinned, single-record calculation without querying or writing."
  alias Crm.Contracts.{Companies, CustomFields, Opportunities, OrganizationMetrics}
  alias Crm.Metrics.Formula.Quantity
  alias EhosContract.{Actor, Authorizer, Model}

  @records %{
    company:
      {Companies, ~w(crm.list_companies crm.find_company), "crm.list_company_custom_values"},
    opportunity:
      {Opportunities, ~w(crm.list_opportunities crm.find_opportunity),
       "crm.list_opportunity_custom_values"}
  }

  @doc "Convert a zero-based record lifecycle revision into the evaluator's positive generation."
  @spec generation(term()) :: pos_integer() | :unavailable
  def generation(n) when is_integer(n) and n in 0..9_223_372_036_854_775_806, do: n + 1
  def generation(_), do: :unavailable

  @spec authorized?(term(), term(), term()) :: boolean()
  def authorized?(
        %{inputs: inputs, kind: kind} = pinned,
        %{inputs: versions} = current,
        %Actor{
          kind: :credential,
          act: nil,
          subject: subject,
          capabilities: %MapSet{},
          scopes: scopes
        } = actor
      )
      when is_map(inputs) and not is_struct(inputs) and map_size(inputs) <= 32 and
             is_map(versions) and is_map(scopes) and
             is_binary(subject) and subject != "" do
    map_size(pinned) == 15 and valid?(pinned) and
      Map.delete(pinned, :inputs) === Map.delete(current, :inputs) and
      grants?(actor, kind, inputs) and
      Enum.all?(inputs, fn {id, source} ->
        identifier?(id) and id != pinned.metric and Map.get(versions, id) === source and
          valid_source?(source, pinned.date)
      end)
  end

  def authorized?(_, _, _), do: false

  @doc "Validate a reconstructed prefix independently of the current values, after live authorization."
  @spec historical?(map(), map(), struct()) :: boolean()
  def historical?(pinned, current, actor) do
    Enum.all?([:kind, :record, :metric, :scope], &(pinned[&1] == current[&1])) and
      valid?(pinned) and valid?(current) and
      grants?(actor, current.kind, current.inputs) and grants?(actor, pinned.kind, pinned.inputs) and
      Crm.Authorizer.direct?(actor, "crm.#{pinned.kind}_custom_value_history") and
      Enum.all?(current.inputs, fn {_, input} -> valid_source?(input, current.date) end) and
      Enum.all?(pinned.inputs, fn {id, input} ->
        identifier?(id) and valid_source?(input, pinned.date)
      end)
  end

  defp valid?(%{
         metric: metric,
         version: version,
         revision: revision,
         scope: "explicit_grants",
         state: :active,
         kind: kind,
         record: record,
         lifecycle: lifecycle,
         erased: false,
         date: date,
         expression_version: expression_version,
         evaluator: 1,
         expression: expression,
         unit: unit
       })
       when kind in [:company, :opportunity] and is_binary(expression) and is_binary(unit) do
    identifier?(metric) and identifier?(record) and date?(date) and
      Enum.all?([version, revision, lifecycle, expression_version], &version?/1)
  end

  defp valid?(_), do: false

  defp valid_source?(
         %{
           kind: :field,
           version: version,
           lifecycle: lifecycle,
           revision: revision,
           state: :active,
           erased: false,
           unit: unit,
           value: value
         } = s,
         _
       )
       when map_size(s) == 8 do
    version?(version) and version?(lifecycle) and Quantity.unit(unit) != :invalid and
      field_value?(revision, value, unit)
  end

  defp valid_source?(
         %{
           kind: :parameter,
           version: version,
           year: year,
           source: source,
           from: first,
           through: last,
           unit: unit,
           value: value
         } = s,
         date
       )
       when map_size(s) == 8 do
    version?(version) and identifier?(source) and year === date.year and date?(first) and
      date?(last) and
      Date.compare(first, date) != :gt and Date.compare(date, last) != :gt and
      Quantity.parse(Quantity.unit(unit), value) != :invalid
  end

  defp valid_source?(_, _), do: false

  defp field_value?(0, :never, _), do: true
  defp field_value?(revision, :cleared, _), do: version?(revision)

  defp field_value?(revision, value, unit),
    do: version?(revision) and Quantity.parse(Quantity.unit(unit), value) != :invalid

  defp version?(n), do: is_integer(n) and n in 1..9_223_372_036_854_775_807

  defp identifier?(id),
    do: is_binary(id) and byte_size(id) in 1..128 and Regex.match?(~r/\A[a-zA-Z0-9._-]+\z/, id)

  defp date?(%Date{calendar: Calendar.ISO, year: y, month: m, day: d})
       when is_integer(y) and is_integer(m) and is_integer(d) and y in 1..9999,
       do: Calendar.ISO.valid_date?(y, m, d)

  defp date?(_), do: false

  defp grants?(actor, kind, inputs) do
    {contract, reads, values} = Map.fetch!(@records, kind)
    fields = Enum.any?(inputs, fn {_, source} -> match?(%{kind: :field}, source) end)

    permits?(actor, OrganizationMetrics, ~w(crm.list_metrics crm.find_metric)) and
      permits?(actor, contract, reads) and
      (not fields or
         (permits?(actor, CustomFields, ["crm.find_custom_field"]) and
            permits?(actor, contract, [values])))
  end

  # Auth.authorize records a decision. This pure check only narrows evidence
  # already authorized by the caller, including the unrestricted scope rule.
  defp permits?(actor, contract, names) do
    model = Model.fetch(contract)
    declared = Model.capabilities(contract)

    Enum.all?(names, fn name ->
      request = %Authorizer.Request{
        contract: contract,
        contract_id: model.id,
        version: model.version,
        capability: name,
        kind: :query
      }

      match?(%{kind: :query, scope: nil}, declared[name]) and not Map.has_key?(actor.scopes, name) and
        Authorizer.check(actor, request) == :ok
    end)
  end
end

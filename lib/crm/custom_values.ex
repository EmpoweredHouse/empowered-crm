defmodule Crm.CustomValues do
  @moduledoc "Unrestricted human access to a single kind of record and field."
  alias Crm.{Authorizer, CustomFields}

  @records [
    company: Crm.Contracts.Companies,
    person: Crm.Contracts.People,
    opportunity: Crm.Contracts.Opportunities
  ]
  @actions (for {kind, _} <- @records, op <- [:set, :clear, :current, :history], into: %{} do
              name =
                case op do
                  :current -> "list_#{kind}_custom_values"
                  :history -> "#{kind}_custom_value_history"
                  _ -> "#{op}_#{kind}_custom_value"
                end

              {"crm." <> name, {kind, op}}
            end)
  @spec actions() :: [String.t()]
  def actions, do: Map.keys(@actions)
  @spec action(String.t()) :: {atom(), atom()}
  def action(name), do: Map.fetch!(@actions, name)
  @spec id(atom()) :: atom()
  def id(kind), do: String.to_existing_atom("#{kind}_id")
  @spec allowed?(struct(), atom(), atom()) :: boolean()
  def allowed?(%EhosContract.Actor{kind: :credential, act: nil} = actor, kind, op) do
    contract = @records[kind]

    reads =
      ["crm.list_#{kind}_custom_values"] ++
        if(op == :history, do: ["crm.#{kind}_custom_value_history"], else: [])

    writes =
      if op in [:set, :clear],
        do: ["crm.edit_#{kind}", "crm.#{op}_#{kind}_custom_value"],
        else: []

    CustomFields.reads?(actor, kind) and CustomFields.permits?(actor, "find_custom_field") and
      Authorizer.permits?(actor, contract, "#{kind}_id", reads) and
      Authorizer.permits?(actor, contract, "#{kind}_id", writes, :command)
  end

  def allowed?(_, _, _), do: false

  @spec valid_input?(atom(), atom(), map()) :: boolean()
  def valid_input?(_, :current, %{"record_ids" => ids}) when is_binary(ids) do
    list = String.split(ids, ",")

    length(list) in 1..100 and Enum.uniq(list) == list and
      Enum.all?(list, &CustomFields.Rules.id?/1)
  end

  def valid_input?(kind, :history, %{"cursor" => c, "limit" => n} = p)
      when is_integer(n) or is_binary(n) do
    cursor(c) != :invalid and to_string(n) in Enum.map(1..100, &to_string/1) and
      CustomFields.Rules.id?(p["#{kind}_id"])
  end

  def valid_input?(_, _, _), do: false
  @spec cursor(term()) :: :invalid | :start | pos_integer()
  def cursor("start"), do: :start

  def cursor(c) when is_binary(c) and byte_size(c) <= 19 do
    case Integer.parse(c) do
      {i, ""} when i in 1..9_223_372_036_854_775_807 ->
        if to_string(i) == c, do: i, else: :invalid

      _ ->
        :invalid
    end
  end

  def cursor(_), do: :invalid

  @spec matches?(struct(), map()) :: boolean()
  def matches?(e, p) do
    expected = %{
      "field_id" => e.field_id,
      "expected_revision" => e.revision - 1,
      "expected_field_version" => e.field_version,
      "expected_lifecycle_revision" => e.lifecycle_revision
    }

    record = Map.take(e, [:company_id, :person_id, :opportunity_id])
    value = if Map.has_key?(e, :value_json), do: %{"value_json" => e.value_json}, else: %{}

    Map.merge(expected, value) |> Map.merge(Map.new(record, fn {k, v} -> {to_string(k), v} end)) ===
      p
  end
end

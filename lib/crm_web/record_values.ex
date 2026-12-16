defmodule CrmWeb.RecordValues do
  @moduledoc "Typed editors and shared cells use the same permission-checked record queries."
  alias Crm.CustomValues
  alias CrmWeb.ContractCall, as: Call

  @spec cells(map(), list(), list()) :: map()
  def cells(_, [], _), do: %{}
  def cells(_, _, []), do: %{}

  def cells(a, fields, rows) do
    key = CustomValues.id(a.kind)
    ids = Enum.map_join(rows, ",", &Map.fetch!(&1, key))

    with {:ok, actor} when actor == a.actor <- Call.actor(a.session),
         true <-
           Crm.Authorizer.permits?(
             actor,
             Crm.Contracts.WorkspaceDirectoryViews,
             "workspace_view_id",
             ~w(crm.list_workspace_views crm.find_workspace_view)
           ),
         true <- Crm.WorkspaceViews.Definition.directory?(actor, a.kind),
         true <- a.kind != :person or Crm.WorkspaceViews.Definition.directory?(actor, :company) do
      custom =
        for f <- fields,
            not String.starts_with?(f.field_id, "metric:"),
            row <- current(actor, a.kind, ids, f.field_id),
            into: %{},
            do: {{f.field_id, Map.fetch!(row, key)}, display(row, f)}

      Map.merge(custom, booking_cells(actor, a.kind, fields, rows))
    else
      _ -> %{}
    end
  end

  defp booking_cells(actor, :company, fields, rows) do
    for %{abv: true, field_id: "metric:" <> id = key} <- fields,
        company <- rows,
        %{metric_id: ^id} = r <- [
          Call.row(actor, "crm.find_company_abv", %{
            company_id: company.company_id,
            surface: "table"
          })
        ],
        into: %{},
        do: {{key, company.company_id}, CrmWeb.BookingPanel.label(r)}
  end

  defp booking_cells(_, _, _, _), do: %{}

  @spec load(map(), map()) :: map() | nil
  def load(a, opts) do
    %{kind: k, id: id} = a.tab_record

    with {:ok, actor} when actor.subject == a.actor.subject <- Call.actor(a.session),
         true <-
           CustomValues.allowed?(actor, k, :current) and
             Crm.CustomFields.permits?(actor, "list_custom_fields") do
      status = opts[:status] || :active
      cursor = opts[:cursor] || "start"
      history = CustomValues.allowed?(actor, k, :history)

      fields =
        Call.rows(actor, "crm.list_custom_fields", %{
          record_kind: k,
          status: status,
          cursor: cursor,
          limit: 11
        })

      entries =
        for f <- Enum.take(fields, 10) do
          row = if status == :active, do: List.first(current(actor, k, id, f.field_id))

          %{
            field: f,
            row: row,
            label: display(row, f),
            constraints: Jason.decode!(f.constraints, floats: :decimals),
            changes:
              if(history and opts[:history] == f.field_id,
                do: changes(actor, k, id, f, opts[:before] || "start")
              )
          }
        end

      if Call.actor(a.session) == {:ok, actor} do
        %{
          actor: actor,
          entries: entries,
          status: status,
          cursor: cursor,
          history: history,
          set: CustomValues.allowed?(actor, k, :set),
          clear: CustomValues.allowed?(actor, k, :clear),
          next: if(length(fields) > 10, do: Enum.at(fields, 9).field_id),
          opts: opts
        }
      end
    else
      _ -> nil
    end
  end

  defp current(actor, k, ids, field),
    do: Call.rows(actor, "crm.list_#{k}_custom_values", %{record_ids: ids, field_id: field})

  defp changes(actor, k, id, f, before) do
    params = %{CustomValues.id(k) => id, field_id: f.field_id, cursor: before, limit: 10}

    for row <- Call.rows(actor, "crm.#{k}_custom_value_history", params) do
      original =
        Call.row(actor, "crm.find_custom_field", %{
          field_id: f.field_id,
          version: row.field_version
        })

      %{
        revision: row.revision,
        version: row.field_version,
        name: original && original.name,
        label: if(original, do: display(row, original), else: "Unavailable")
      }
    end
  end

  @spec submit(map(), String.t(), map()) :: {:ok, term()} | {:error, String.t()}
  def submit(
        %{values: %{actor: actor} = state, tab_record: %{kind: k, id: id}} = a,
        op,
        %{"field" => field, "submission" => key} = p
      )
      when op in ["set", "clear"] do
    with {:ok, ^actor} <- Call.actor(a.session),
         true <- key == a.value_key,
         %{field: f, row: %{} = r} = entry <-
           Enum.find(state.entries, &(&1.field.field_id == field)),
         true <- r.field_version == f.version,
         true <- if(op == "set", do: state.set, else: state.clear and r.status == :set),
         params = %{
           CustomValues.id(k) => id,
           field_id: field,
           expected_field_version: f.version,
           expected_revision: r.revision,
           expected_lifecycle_revision: r.lifecycle_revision
         },
         {:ok, input} <- input(op, params, entry, p["custom_value"]) do
      Call.command(actor, "crm.#{op}_#{k}_custom_value", input, key)
    else
      _ -> {:error, "Check the value and the latest record before trying again."}
    end
  end

  def submit(_, _, _), do: {:error, "Reload the record before trying again."}

  defp input("clear", params, _, _), do: {:ok, params}

  defp input("set", params, %{field: f, constraints: c}, raw) when is_binary(raw) do
    with {:ok, json} <- encode(f.field_type, raw, c),
         do: {:ok, Map.put(params, :value_json, json)}
  end

  defp input(_, _, _, _), do: :error

  defp encode(:number, v, _) do
    if Regex.match?(~r/\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z/, v),
      do: {:ok, ~s|{"type":"number","value":#{v}}|},
      else: :error
  end

  defp encode(:money, v, c) do
    with true <- Regex.match?(~r/\A-?[0-9]+(?:\.[0-9]{1,6})?\z/, v),
         [whole, frac] <- String.split(v <> ".", ".") |> Enum.take(2) do
      n = String.to_integer(whole <> String.pad_trailing(frac, 6, "0"))
      Jason.encode(%{type: :money, value: %{amount_micros: n, currency_code: c["currency"]}})
    end
  end

  defp encode(:boolean, v, _) when v in ["true", "false"],
    do: Jason.encode(%{type: :boolean, value: v == "true"})

  defp encode(type, v, _), do: Jason.encode(%{type: type, value: v})
  defp display(nil, _), do: "Unavailable"
  defp display(%{status: :never_entered}, _), do: "Never entered"
  defp display(%{status: :cleared}, _), do: "Cleared"

  defp display(%{value_json: json}, field) do
    case Jason.decode!(json, floats: :decimals) do
      %{"value" => %{"amount_micros" => n, "currency_code" => c}} ->
        c <>
          " " <> Decimal.to_string(Decimal.new(if(n < 0, do: -1, else: 1), abs(n), -6), :normal)

      %{"type" => "single_choice", "value" => v} ->
        Enum.find_value(Jason.decode!(field.constraints)["options"], "Unavailable", fn o ->
          if o["id"] == v, do: o["label"]
        end)

      %{"value" => v} ->
        to_string(v)
    end
  end
end

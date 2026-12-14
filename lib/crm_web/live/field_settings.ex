defmodule CrmWeb.Live.FieldSettings do
  @moduledoc "Field administration uses the current session on every interaction."
  alias CrmWeb.ContractCall, as: Call
  alias Crm.CustomFields
  @actions ~w(define_custom_field revise_custom_field archive_custom_field)
  @kinds [:company, :person, :opportunity]

  @spec admin?(struct()) :: boolean()
  def admin?(actor),
    do:
      Enum.any?(@actions, &allowed?(actor, &1)) or
        CustomFields.permits?(actor, "custom_field_dependencies")

  defp allowed?(actor, action),
    do:
      Crm.Authorizer.permits?(
        actor,
        Crm.Contracts.CustomFields,
        "field_id",
        ["crm." <> action],
        :command
      )

  @spec load(map(), map()) :: map()
  def load(session, opts) do
    with {:ok, actor} <- Call.actor(session), true <- admin?(actor) do
      kinds = Enum.filter(@kinds, &CustomFields.reads?(actor, &1))
      kind = if opts[:kind] in kinds, do: opts.kind, else: List.first(kinds)
      status = Map.get(opts, :status, :active)
      cursor = Map.get(opts, :cursor, "start")

      read =
        kind != nil and CustomFields.permits?(actor, "list_custom_fields") and
          CustomFields.permits?(actor, "find_custom_field")

      rows =
        if read,
          do:
            Call.rows(actor, "crm.list_custom_fields", %{
              record_kind: kind,
              status: status,
              cursor: cursor,
              limit: 11
            }),
          else: []

      selected =
        if read and opts[:id], do: Call.row(actor, "crm.find_custom_field", %{field_id: opts.id})

      current = if selected && selected.record_kind == kind, do: selected

      version =
        if current && opts[:version],
          do:
            Call.row(actor, "crm.find_custom_field", %{
              field_id: current.field_id,
              version: opts.version
            }),
          else: current

      dependency =
        if current && CustomFields.permits?(actor, "custom_field_dependencies"),
          do: Call.row(actor, "crm.custom_field_dependencies", %{field_id: current.field_id})

      %{
        actor: actor,
        kinds: kinds,
        kind: kind,
        status: status,
        rows: Enum.take(rows, 10),
        more: length(rows) > 10,
        cursor: cursor,
        read: read,
        current: current,
        version: version,
        dependency: dependency,
        define: allowed?(actor, "define_custom_field"),
        revise: allowed?(actor, "revise_custom_field"),
        archive: allowed?(actor, "archive_custom_field"),
        key: Ecto.UUID.generate(),
        id: Ecto.UUID.generate()
      }
    else
      _ -> nil
    end
  end

  @spec submit(map(), map(), String.t(), map()) :: {:ok, map()} | {:error, String.t()}
  def submit(session, state, op, attrs) do
    with {:ok, actor} when actor == state.actor <- Call.actor(session),
         true <- state.read and state.kind in @kinds and allowed?(actor, op <> "_custom_field"),
         {:ok, params} <- input(state, op, attrs),
         {:ok, %{events: [event]}} <-
           Call.command(actor, "crm." <> op <> "_custom_field", params, state.key),
         true <-
           event.field_id == params.field_id and
             event.version == Map.get(params, :expected_version, 0) + 1,
         %{} = updated <-
           load(session, %{
             kind: state.kind,
             id: event.field_id,
             status: if(op == "archive", do: :archived, else: :active)
           }),
         true <-
           updated.actor == actor and updated.current != nil and
             Map.drop(Call.encode(updated.current), ["status"]) == Call.encode(event) do
      {:ok, updated}
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Unable to confirm this version. Refresh and check your access."}
    end
  end

  defp input(%{current: nil} = state, "define", %{"key" => key, "type" => type} = attrs)
       when is_binary(key) and is_binary(type) do
    with {:ok, fields} <- fields(attrs, type) do
      {:ok,
       Map.merge(fields, %{
         field_id: state.id,
         record_kind: state.kind,
         key: String.trim(key),
         field_type: type
       })}
    end
  end

  defp input(%{current: %{status: :active} = f, version: f}, "revise", attrs) do
    with {:ok, fields} <- fields(attrs, to_string(f.field_type)),
         do: {:ok, Map.merge(fields, %{field_id: f.field_id, expected_version: f.version})}
  end

  defp input(%{current: %{status: :active} = f, version: f}, "archive", _),
    do: {:ok, %{field_id: f.field_id, expected_version: f.version}}

  defp input(_, _, _), do: :invalid

  defp fields(%{"name" => name, "description" => desc} = a, type)
       when is_binary(name) and is_binary(desc) do
    with {:ok, data} <- constraints(type, a) do
      {:ok,
       %{
         name: String.trim(name),
         description: String.trim(desc),
         read_scope: "explicit_grants",
         edit_scope: "explicit_grants",
         constraints: Jason.encode!(data)
       }}
    end
  end

  defp fields(_, _), do: :invalid

  defp constraints("single_choice", %{"choices" => lines}) when is_binary(lines) do
    choices =
      for line <- String.split(lines, "\n", trim: true) do
        case String.split(line, "=", parts: 2) do
          [id, label] -> %{id: String.trim(id), label: String.trim(label)}
          _ -> nil
        end
      end

    {:ok, %{options: choices}}
  end

  defp constraints("boolean", _), do: {:ok, %{}}

  defp constraints(type, a) do
    keys =
      case type do
        "text" -> ~w(max_length)
        "money" -> ~w(currency min max)
        _ -> ~w(min max)
      end

    data = for k <- keys, a[k] not in [nil, ""], into: %{}, do: {k, value(type, k, a[k])}
    {:ok, data}
  end

  defp value("date", _, s), do: s
  defp value(_, "currency", s), do: s

  defp value(_, _, s) when is_binary(s) do
    case Jason.decode(s, floats: :decimals) do
      {:ok, %Decimal{} = n} -> Jason.Fragment.new(Decimal.to_string(n, :scientific))
      {:ok, n} when is_number(n) -> n
      _ -> nil
    end
  end

  defp value(_, _, _), do: nil
end

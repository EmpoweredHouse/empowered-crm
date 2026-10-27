defmodule CrmWeb.Live.Widgets do
  @moduledoc """
  What a dashboard's widget shows: its list asked as whoever looks at it (`CrmWeb.ContractCall`),
  so a widget over a list their roles do not grant shows that, and nothing of the list; then
  counted, grouped by its field, or the first rows. Ids are shown by the names the viewer may
  read.
  """

  alias Crm.Dashboards.Lists
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}

  @doc "What `widget` shows to the viewer `as`."
  @spec show(term(), map()) :: map()
  def show(as, widget) do
    widget = Records.to_map(widget)

    with {:ok, params} <- Lists.parameters(widget[:parameters]),
         {:ok, rows} when is_list(rows) <- ContractCall.query(as, widget.query, params) do
      group = Records.blank(widget[:group_by])

      %{
        ok: true,
        total: length(rows),
        groups: if(group, do: groups(as, rows, String.to_existing_atom(group)), else: []),
        rows: rows |> Enum.take(10) |> Enum.map(&row_name/1)
      }
    else
      {:error, message} -> %{ok: false, message: message}
      :error -> %{ok: false, message: "Its parameters are not valid."}
    end
  end

  defp groups(as, rows, field) do
    names = names(as, field)

    rows
    |> Enum.group_by(&Map.get(&1, field))
    |> Enum.map(fn {value, rows} -> {label(value, field, names), length(rows)} end)
    |> Enum.sort_by(fn {_label, count} -> -count end)
  end

  defp label(nil, _field, _names), do: "None"
  defp label(value, :stage, _names), do: Labels.stage(value)
  defp label(value, :status, _names), do: Labels.status(value)
  defp label(value, _field, names) when is_map_key(names, value), do: names[value]
  defp label(value, _field, _names), do: to_string(value)

  defp names(as, field) when field in [:company_id],
    do: Map.new(ContractCall.rows(as, "crm.list_companies"), &{&1.company_id, &1.name})

  defp names(as, field) when field in [:person_id, :point_of_contact_id],
    do:
      Map.new(ContractCall.rows(as, "crm.list_people"), &{&1.person_id, Records.person_name(&1)})

  defp names(_as, _field), do: %{}

  defp row_name(%{name: %{} = _full_name} = person), do: Records.person_name(person)
  defp row_name(%{name: name}), do: Records.name(name, "Unnamed")
  defp row_name(%{title: title}), do: Records.name(title, "Untitled")
  defp row_name(_row), do: "A record"

  @doc "The choices of a widget's list, and of what each may be grouped by."
  @spec choices() :: [{String.t(), [String.t()]}]
  def choices, do: for(name <- Lists.names(), do: {name, Lists.groupable(name)})
end

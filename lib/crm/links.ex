defmodule Crm.Links do
  @moduledoc """
  Twenty's targets (NoteTarget, TaskTarget, MessageThreadTarget, CalendarEventTarget): a link from
  a note, a task, a thread or a meeting to exactly one record, a company, a person or an
  opportunity, named by one of three fields. The units keep their links as keys,
  `"company:<id>"`; the read models as a list of ids per kind.
  """

  @kinds [company: :company_id, person: :person_id, opportunity: :opportunity_id]

  @doc "The key of the one record `link` names, or `:error` when it names none or several."
  @spec key(map()) :: {:ok, String.t()} | :error
  def key(link) do
    case for({kind, field} <- @kinds, id = Map.get(link, field), do: "#{kind}:#{id}") do
      [key] -> {:ok, key}
      _none_or_several -> :error
    end
  end

  @doc "`keys` with the record `link` names."
  def add(keys, link),
    do: with({:ok, key} <- key(link), do: Enum.uniq(keys ++ [key]), else: (_ -> keys))

  @doc "`keys` without the record `link` names."
  def remove(keys, link), do: with({:ok, key} <- key(link), do: keys -- [key], else: (_ -> keys))

  @doc "A row's lists of linked ids, none yet."
  def none, do: %{company_ids: [], person_ids: [], opportunity_ids: []}

  @doc "A row's lists of linked ids, with the record `link` names added (`:add`) or removed."
  def change(row, link, how) do
    Enum.reduce(@kinds, row, fn {kind, field}, row ->
      case Map.get(link, field) do
        nil ->
          row

        id ->
          Map.update!(
            row,
            list(kind),
            &if(how == :add, do: Enum.uniq(&1 ++ [id]), else: &1 -- [id])
          )
      end
    end)
  end

  @doc "Every id a row's lists hold, for the column the queries match a record in."
  def ids(row), do: row.company_ids ++ row.person_ids ++ row.opportunity_ids

  defp list(:company), do: :company_ids
  defp list(:person), do: :person_ids
  defp list(:opportunity), do: :opportunity_ids
end

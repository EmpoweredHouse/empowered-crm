defmodule CrmWeb.DirectoryCalendar do
  @moduledoc "UTC day buckets for exactly the authorized directory page."
  alias CrmWeb.{ContractCall, DirectoryControls, RecordQuery}

  @spec load(map(), struct(), DirectoryControls.t(), list()) :: {:ok, map() | nil} | :invalid
  def load(session, actor, %{layout: "calendar"} = controls, rows) do
    with {:ok, dated} <- bucket(session, actor, controls, rows, %{}) do
      {undated, days} = Map.pop(dated, nil, [])
      month = controls.month
      dates = Date.range(month, Date.end_of_month(month))
      others = days |> Map.drop(Enum.to_list(dates)) |> Enum.sort_by(&elem(&1, 0), Date)
      {:ok, %{days: days, dates: dates, others: others, undated: undated}}
    end
  end

  def load(_, _, _, _), do: {:ok, nil}

  defp bucket(_, _, _, [], groups),
    do: {:ok, Map.new(groups, fn {date, rows} -> {date, Enum.reverse(rows)} end)}

  defp bucket(session, actor, c, [row | rest], groups) do
    with {:ok, date} <- day(session, actor, c, row) do
      bucket(session, actor, c, rest, Map.update(groups, date, [row], &[row | &1]))
    end
  end

  defp day(_, _, %{date_field: "added"}, %{added_at: at}), do: utc(at)
  defp day(_, _, %{kind: :person, date_field: "changed"}, %{changed_at: at}), do: utc(at)

  defp day(session, actor, %{kind: :company, date_field: "changed", trash: trash}, %{
         company_id: id
       }) do
    with {:ok, ^actor} <- ContractCall.actor(session),
         {:ok, %{company_id: ^id, deleted_at: deleted, changed_at: at}} <-
           RecordQuery.current().read(actor, "crm.find_company", %{company_id: id}),
         {:ok, deleted_day} <- utc(deleted),
         true <- trash == (deleted_day != nil) do
      utc(at)
    else
      _ -> :invalid
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> :invalid
  end

  defp day(_, _, _, _), do: :invalid

  defp utc(nil), do: {:ok, nil}

  defp utc(%DateTime{} = at),
    do: {:ok, at |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_date()}

  defp utc(_), do: :invalid
end

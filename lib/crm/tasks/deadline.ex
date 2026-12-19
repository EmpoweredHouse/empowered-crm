defmodule Crm.Tasks.Deadline do
  @moduledoc """
  Calendar labels use UTC midnight. One Warsaw calendar snapshot serves every
  task in a list, irrespective of how many dates or viewers it contains.
  """

  @type window :: %{
          now: DateTime.t(),
          today: Date.t(),
          tomorrow: DateTime.t(),
          later: DateTime.t()
        }
  @type group :: :done | :undated | :overdue | :today | :next_seven_days | :later

  @spec valid?(map()) :: boolean()
  def valid?(%{due_kind: nil}), do: true
  def valid?(%{due_at: nil}), do: false
  def valid?(%{due_kind: :instant}), do: true
  def valid?(%{due_kind: :calendar_day, due_at: at}), do: midnight?(at)

  @spec ambiguous?(map()) :: boolean()
  def ambiguous?(%{due_kind: nil, due_at: %DateTime{} = at}), do: midnight?(at)
  def ambiguous?(_), do: false

  defp midnight?(at), do: Time.compare(DateTime.to_time(at), ~T[00:00:00]) == :eq

  @spec window(DateTime.t()) :: window()
  def window(now) do
    %{rows: [[today, tomorrow, later]]} =
      Crm.ReadModels.repo().query!(
        """
        SELECT today, (today + 1)::timestamp AT TIME ZONE 'Europe/Warsaw',
                      (today + 8)::timestamp AT TIME ZONE 'Europe/Warsaw'
        FROM (SELECT ($1::timestamptz AT TIME ZONE 'Europe/Warsaw')::date AS today) d
        """,
        [now]
      )

    %{now: now, today: today, tomorrow: tomorrow, later: later}
  end

  @spec classify(map(), window()) :: group()
  def classify(%{status: :done}, _), do: :done
  def classify(%{due_at: nil}, _), do: :undated

  def classify(%{due_kind: :calendar_day, due_at: at}, window) do
    case Date.diff(DateTime.to_date(at), window.today) do
      n when n < 0 -> :overdue
      0 -> :today
      n when n <= 7 -> :next_seven_days
      _ -> :later
    end
  end

  def classify(%{due_at: at}, window) do
    cond do
      DateTime.before?(at, window.now) -> :overdue
      DateTime.before?(at, window.tomorrow) -> :today
      DateTime.before?(at, window.later) -> :next_seven_days
      true -> :later
    end
  end
end

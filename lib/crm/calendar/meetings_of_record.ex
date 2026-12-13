defmodule Crm.Calendar.MeetingsOfRecord do
  @moduledoc """
  Meetings naming the record's people or linked by hand, latest first. Verify
  each import before using its content, participants or conference details.
  """

  use Crm.Contracts.Calendar, query: :meetings_of_record

  import Ecto.Query

  alias Crm.Calendar.MeetingsTable
  alias Crm.Communication.ImportHistory
  alias Crm.Contracts.Calendar
  alias Crm.{Communication, Links, ReadModels}
  alias EhosContract.{Actor, Codec, Consumer, Model}

  @impl true
  def meetings_of_record(%MeetingsOfRecord{record_id: id}, ctx), do: visible(id, ctx[:actor])

  @doc "Current visible meetings for record and timeline reads."
  @spec visible(String.t(), Actor.t() | nil) :: [struct()]
  def visible(id, actor) do
    Communication.snapshot(fn ->
      people = Communication.people_of(id)

      candidates =
        from(r in "meetings",
          where:
            not r.canceled and
              (fragment("? && ?::text[]", r.person_ids, ^people) or
                 fragment("? = ANY(?)", ^id, r.record_ids))
        )

      for {row, level} <- verified(candidates, actor),
          id in Links.ids(row) or Enum.any?(row.participants, &(&1.person_id in people)) do
        shared(row, level)
      end
      |> Enum.sort_by(&sort_key/1)
    end)
  end

  @doc """
  Effective access by typed meeting ID. Only :everything with a separate file
  grant can qualify for meeting files. An absent key denies access.
  """
  @spec access([String.t()], Actor.t() | nil) :: %{String.t() => :everything | :metadata}
  def access(ids, actor) do
    Communication.snapshot(fn ->
      candidates = from(r in "meetings", where: not r.canceled and r.calendar_event_id in ^ids)
      Map.new(verified(candidates, actor), fn {row, level} -> {row.calendar_event_id, level} end)
    end)
  end

  defp verified(query, actor) do
    items =
      MeetingsTable.table()
      |> ReadModels.rows(query, Row)
      |> ImportHistory.verified(:calendar, actor)

    restore(items)
  end

  @spec restore(list()) :: [{struct(), atom()}]
  def restore(items) do
    recovered = recover(for {_, _, event} <- items, event != nil, do: event)

    rows =
      for {row, level, _} <- items do
        {Map.merge(row, Map.get(recovered, row.calendar_event_id, %{})), level}
      end

    Communication.surviving(rows, :organizer_id)
  end

  # A legacy sync may have replaced the row after disconnect. Keep current links
  # and read only the last in-window snapshot through the engine's erasure keys.
  defp recover([]), do: %{}

  defp recover(events) do
    Consumer.decode_all!(Model.fetch(Calendar), Codec.values(Crm.Domain), events)
    |> Map.new(fn event ->
      fields = ReadModels.take(event, MeetingsTable.changing())
      {event.calendar_event_id, fields}
    end)
  end

  defp shared(row, :everything), do: row

  defp shared(row, :metadata) do
    %{
      row
      | title: nil,
        description: nil,
        location: nil,
        conference_solution: nil,
        conference_link: nil
    }
  end

  defp sort_key(%{starts_at: nil} = row), do: {1, 0, row.calendar_event_id}

  defp sort_key(row),
    do: {0, -DateTime.to_unix(row.starts_at, :microsecond), row.calendar_event_id}
end

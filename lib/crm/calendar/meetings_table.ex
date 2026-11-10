defmodule Crm.Calendar.MeetingsTable do
  @moduledoc """
  The read model `meetings`: one row per imported meeting, as it was last changed, with the
  records members linked it to by hand; beside it the people its participants were matched to and
  every correspondent it names, for the queries and for erasure.
  """

  use Crm.Contracts.Calendar, read_model: :meetings

  import Ecto.Query

  alias Crm.{Links, ReadModels}

  @changing [
    :organizer_id,
    :title,
    :description,
    :location,
    :starts_at,
    :ends_at,
    :full_day,
    :conference_solution,
    :conference_link,
    :participants
  ]

  @doc "The fields a change of a meeting changes."
  def changing, do: @changing

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Calendar,
      read_model: :meetings,
      table: "meetings",
      key: :calendar_event_id,
      columns: &columns/1
    }

  defp columns(row),
    do: %{
      connected_account_id: row.connected_account_id,
      starts_at: row.starts_at,
      canceled: row.canceled,
      record_ids: Links.ids(row),
      person_ids:
        row.participants |> Enum.map(&Map.get(&1, :person_id)) |> Enum.reject(&is_nil/1),
      correspondent_ids:
        Enum.uniq([row.organizer_id | Enum.map(row.participants, & &1.correspondent_id)])
    }

  @impl true
  def meeting_imported(%MeetingImported{calendar_event_id: id} = event) do
    links =
      with %{} = row <- ReadModels.get(table(), id), do: Map.take(row, Map.keys(Links.none()))

    ReadModels.put(
      table(),
      ReadModels.take(event, [:calendar_event_id, :connected_account_id | @changing])
      |> Map.merge(links || Links.none())
      |> Map.put(:canceled, false)
    )
  end

  @impl true
  def meeting_changed(%MeetingChanged{} = event),
    do:
      ReadModels.update(
        table(),
        event.calendar_event_id,
        &Map.merge(&1, ReadModels.take(event, @changing))
      )

  @impl true
  def meeting_canceled(%MeetingCanceled{calendar_event_id: id}),
    do: ReadModels.update(table(), id, &%{&1 | canceled: true})

  @impl true
  def linked(%Linked{} = event),
    do: ReadModels.update(table(), event.calendar_event_id, &Links.change(&1, event, :add))

  @impl true
  def unlinked(%Unlinked{} = event),
    do: ReadModels.update(table(), event.calendar_event_id, &Links.change(&1, event, :remove))

  @impl true
  def forget(:correspondent, id) do
    for meeting <-
          ReadModels.repo().all(
            from(r in "meetings",
              where: fragment("? = ANY(?)", ^id, r.correspondent_ids),
              select: r.calendar_event_id
            )
          ) do
      ReadModels.update(table(), meeting, &without(&1, id))
    end

    :ok
  end

  defp without(row, id) do
    row =
      if row.organizer_id == id,
        do: %{row | title: nil, description: nil, location: nil, conference_link: nil},
        else: row

    participants =
      for participant <- row.participants do
        if participant.correspondent_id == id,
          do: %{participant | handle: nil, display_name: nil},
          else: participant
      end

    %{row | participants: participants}
  end

  @impl true
  def reset, do: ReadModels.reset(table())
end

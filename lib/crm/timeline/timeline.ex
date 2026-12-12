defmodule Crm.Timeline.Timeline do
  @moduledoc "A record's timeline, newest first."

  use Crm.Contracts.Timeline, query: :timeline

  import Ecto.Query

  alias Crm.{Communication, ReadModels}
  alias Crm.Calendar.MeetingsOfRecord
  alias Crm.Messages.{EmailsOfRecord, ThreadsLinkedToRecord}
  alias Crm.Timeline.Activities

  @impl true
  def timeline(%Timeline{record_id: id}, ctx) do
    Communication.snapshot(fn ->
      rows = activities(id)
      visible = sources(rows, id, ctx[:actor])
      Enum.filter(rows, &visible?(&1, visible))
    end)
  end

  defp activities(id) do
    ReadModels.rows(
      Activities.table(),
      from(r in "timeline_activities",
        where: r.record_id == ^id,
        order_by: [desc: r.happened_at, desc: r.activity_id]
      ),
      Row
    )
  end

  # Only load channels referenced by this record. Keep their ID spaces separate.
  defp sources(rows, id, actor) do
    rows
    |> MapSet.new(&source(&1.name))
    |> Map.new(fn channel -> {channel, ids(channel, id, actor)} end)
  end

  defp source("email.imported"), do: :email
  defp source(name) when name in ~w(thread.linked thread.unlinked), do: :thread

  defp source(name) when name in ~w(meeting.imported meeting.linked meeting.unlinked),
    do: :meeting

  defp source("meeting." <> _), do: :unknown
  defp source("email." <> _), do: :unknown
  defp source("thread." <> _), do: :unknown
  defp source(_), do: :ordinary

  defp ids(:email, id, actor), do: MapSet.new(EmailsOfRecord.visible(id, actor), & &1.message_id)

  defp ids(:thread, id, actor),
    do: MapSet.new(ThreadsLinkedToRecord.visible(id, actor), & &1.message_thread_id)

  defp ids(:meeting, id, actor),
    do: MapSet.new(MeetingsOfRecord.visible(id, actor), & &1.calendar_event_id)

  defp ids(_, _, _), do: MapSet.new()

  defp visible?(row, visible) do
    case source(row.name) do
      :ordinary -> true
      channel -> MapSet.member?(visible[channel], row.linked_record_id)
    end
  end
end

defmodule Crm.Communication.ImportHistory do
  @moduledoc """
  Checks a candidate against its own connection's import window. Required identity
  tags cover every v1 event in these two streams, including manual meeting links.
  Keep personal fields sealed except when recovering an overwritten meeting.
  """

  alias Crm.Accounts.RetainedHistory
  alias EhosContract.{Key, Store}

  @mail "crm.messages.email_imported"
  @initial "crm.calendar.meeting_imported"
  @change "crm.calendar.meeting_changed"
  @links ~w(crm.calendar.linked crm.calendar.unlinked)
  @calendar [@initial, @change, "crm.calendar.meeting_canceled" | @links]

  @spec verified([map()], :mail | :calendar, EhosContract.Actor.t() | nil) ::
          [{map(), atom(), EhosContract.Event.t() | nil}]
  def verified(rows, channel, actor) do
    policies = RetainedHistory.resolve(Enum.map(rows, & &1.connected_account_id), channel, actor)

    authorized(rows, channel, policies)
  end

  @spec authorized([map()], atom(), map()) :: [{map(), atom(), EhosContract.Event.t() | nil}]
  def authorized(rows, channel, policies) do
    rows
    |> Enum.filter(&Map.has_key?(policies, &1.connected_account_id))
    |> Enum.chunk_every(100)
    |> Enum.flat_map(&batch(&1, channel, policies))
  end

  defp batch(rows, channel, policies) do
    {unit, field, types} = source(channel)
    query = for row <- rows, do: %{types: types, tags: [Key.tag(field, Map.fetch!(row, field))]}
    {events, _head} = Store.read_query(Crm.Repo, query)
    streams = Enum.group_by(events, & &1.payload[Atom.to_string(field)])

    for row <- rows,
        id = Map.fetch!(row, field),
        String.trim(id) != "",
        policy = Map.fetch!(policies, row.connected_account_id),
        stream = Key.stream(unit, [id]),
        events = Map.get(streams, id, []),
        complete?(events, field, id, stream),
        {:ok, recovery} <- [check(row, events, policy)] do
      {row, policy.visibility, recovery}
    end
  end

  defp source(:mail), do: {:message, :message_id, [@mail]}
  defp source(:calendar), do: {:calendar_event, :calendar_event_id, @calendar}

  defp complete?(events, field, id, stream) do
    tag = Key.tag(field, id)

    events
    |> Enum.with_index(1)
    |> Enum.all?(fn {event, version} ->
      event.schema_version == 1 and event.stream_version == version and
        event.stream_id == stream and tag in event.tags and valid_source?(event)
    end)
  end

  defp valid_source?(%{type: @mail, contract: "crm.messages", actor: "system:mail_sync"}),
    do: true

  defp valid_source?(%{type: type, contract: "crm.calendar", actor: "actor:" <> member})
       when type in @links, do: String.trim(member) != ""

  defp valid_source?(%{type: type, contract: "crm.calendar", actor: "system:calendar_sync"})
       when type in [@initial, @change], do: true

  # Cancellation is final, even if a later change or link exists.
  defp valid_source?(_), do: false

  defp check(%{message_thread_id: thread} = row, [%{type: @mail} = event], policy) do
    if bound?(row, event, policy) and String.trim(thread) != "" and
         event.payload["message_thread_id"] == thread and
         event.payload["sender_id"] == row.sender_id,
       do: {:ok, nil}
  end

  defp check(%{canceled: false} = row, events, policy) do
    with [%{type: @initial} = first | changes] <- Enum.reject(events, &(&1.type in @links)),
         true <- bound?(row, first, policy),
         true <- Enum.all?(changes, &(&1.type == @change)) do
      latest = List.last(changes, first)

      if before_close?(latest, policy) do
        if latest.payload["organizer_id"] == row.organizer_id, do: {:ok, nil}
      else
        {:ok, Enum.find(Enum.reverse(changes), first, &before_close?(&1, policy))}
      end
    else
      _ -> nil
    end
  end

  defp check(_, _, _), do: nil

  defp bound?(row, event, policy) do
    event.payload["connected_account_id"] == row.connected_account_id and
      event.position > policy.opened_at and before_close?(event, policy)
  end

  defp before_close?(event, policy),
    do: is_nil(policy.closed_at) or event.position < policy.closed_at
end

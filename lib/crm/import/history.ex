defmodule Crm.Import.History do
  @moduledoc """
  Classifies provider items under the append lock. Only a scoped provider
  key and a valid original prove a repeat. Secondary identifiers can raise
  doubt about another key, never make two records the same.
  """
  import Ecto.Query
  alias Crm.Accounts.{ConnectionHistory, Sources}
  alias Crm.Import.Ids
  alias Crm.Repo
  alias EhosContract.{Event, Key, Store}

  @mail %{
    kind: "message",
    unit: :message,
    field: :message_id,
    contract: "crm.messages",
    type: "crm.messages.email_imported",
    actor: "system:mail_sync",
    hint: "header_message_id"
  }
  @calendar %{
    kind: "meeting",
    unit: :calendar_event,
    field: :calendar_event_id,
    contract: "crm.calendar",
    type: "crm.calendar.meeting_imported",
    actor: "system:calendar_sync",
    hint: "ical_uid"
  }

  @spec classify(map(), atom(), [map()], :delta | :replay) :: [
          {map(), :keep | :repeat | :skip | :defer}
        ]
  def classify(account, channel, items, mode) do
    id = account.connected_account_id
    current = ConnectionHistory.read(id)

    case Sources.read(id, current, channel) do
      %{} = proof ->
        spec = if channel == :mail, do: @mail, else: @calendar
        others = periods(account, channel, proof)
        hints = hints(Map.keys(others), spec, items)
        periods = Map.put(others, id, %{start: proof.position, stop: nil})
        matches = matches(periods, items, spec)

        for item <- items,
            do: {item, decide(item, id, matches[item.provider_id], {spec, mode}, hints)}

      _ ->
        Enum.map(items, &{&1, :defer})
    end
  end

  defp periods(account, channel, proof) do
    owner = account.owner_id
    provider = to_string(account.provider)

    {openings, _} =
      Store.read_query(Repo, [
        %{types: ["crm.accounts.connected"], tags: [Key.tag(:owner_id, owner)]}
      ])

    for event <- openings,
        event.payload["provider"] == provider,
        id = event.payload["connected_account_id"],
        id != account.connected_account_id,
        period = period(id, account, channel, proof),
        period != :independent,
        into: %{},
        do: {id, period}
  end

  defp period(id, account, channel, proof) do
    with %{owner_id: owner, provider: provider} = history
         when owner == account.owner_id and provider == account.provider <-
           ConnectionHistory.read(id),
         %{} = source <- Sources.read(id, history, channel) do
      cond do
        source.issuer == proof.issuer and source.resource_id == proof.resource_id ->
          %{start: source.position, stop: history.closed_at}

        independent?(source, proof) ->
          :independent

        true ->
          :uncertain
      end
    else
      _ -> :uncertain
    end
  end

  # A changed resource for the same principal, or a resource appearing
  # under a different principal, is insufficient proof of independence.
  defp independent?(%{parts: [a | left]}, %{parts: [b | right]}) do
    a != b and MapSet.disjoint?(MapSet.new(left), MapSet.new(right))
  end

  defp hints([], _, _), do: MapSet.new()

  defp hints(ids, spec, items) do
    values = items |> Enum.map(&hint/1) |> Enum.filter(&present?/1)
    tags = Enum.map(ids, &Key.tag(:connected_account_id, &1))

    from(e in Event,
      where: e.type == ^spec.type and fragment("? && ?::text[]", e.tags, ^tags),
      where: fragment("? ->> ?::text", e.payload, ^spec.hint) in ^values,
      select: fragment("? ->> ?::text", e.payload, ^spec.hint),
      distinct: true
    )
    |> Repo.all(log: false)
    |> MapSet.new()
  end

  defp hint(%{header_message_id: id}), do: id
  defp hint(item), do: item[:ical_uid]
  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  # Load only identity and ordering, in one query per batch. A canceled or
  # erased record still has an original even if no readable projection exists.
  defp matches(periods, items, spec) do
    candidates =
      for {connection, period} <- periods, item <- items, into: %{} do
        id = Ids.of(spec.kind, connection, item.provider_id)
        {Key.stream(spec.unit, [id]), {item.provider_id, connection, id, period}}
      end

    field = Atom.to_string(spec.field)

    from(e in Event,
      where: e.stream_id in ^Map.keys(candidates),
      order_by: [e.stream_id, e.stream_version],
      select: %{
        stream: e.stream_id,
        version: e.stream_version,
        schema: e.schema_version,
        type: e.type,
        actor: e.actor,
        contract: e.contract,
        position: e.position,
        tags: e.tags,
        id: fragment("? ->> ?::text", e.payload, ^field),
        connection: fragment("? ->> 'connected_account_id'", e.payload)
      }
    )
    |> Repo.all()
    |> Enum.group_by(& &1.stream)
    |> Enum.map(fn {stream, events} ->
      {key, connection, id, period} = Map.fetch!(candidates, stream)
      {key, connection, verified?(events, id, connection, period, spec)}
    end)
    |> Enum.group_by(&elem(&1, 0), fn {_, connection, valid} -> {connection, valid} end)
  end

  defp verified?([first | rest], id, connection, period, spec) do
    is_map(period) and first.position > period.start and
      (is_nil(period.stop) or first.position < period.stop) and
      first.type == spec.type and first.actor == spec.actor and
      first.connection == connection and Key.tag(:connected_account_id, connection) in first.tags and
      consistent?(first, 1, id, spec) and
      Enum.all?(Enum.with_index(rest, 2), fn {event, version} ->
        spec == @calendar and consistent?(event, version, id, spec) and valid_change?(event)
      end)
  end

  defp consistent?(event, version, id, spec) do
    event.contract == spec.contract and event.version == version and event.schema == 1 and
      event.id == id and Key.tag(spec.field, id) in event.tags
  end

  defp valid_change?(%{type: type, actor: "system:calendar_sync"})
       when type in ~w(crm.calendar.meeting_changed crm.calendar.meeting_canceled), do: true

  defp valid_change?(%{type: type, actor: "actor:" <> member})
       when type in ~w(crm.calendar.linked crm.calendar.unlinked), do: present?(member)

  defp valid_change?(_), do: false

  defp decide(item, _, nil, _, hints), do: if(hint(item) in hints, do: :defer, else: :keep)
  # A replay can include unrelated, stale revisions. Only a live delta
  # may change an already recorded meeting.
  defp decide(_, id, [{id, true}], {@calendar, :delta}, _), do: :keep
  defp decide(_, id, [{id, true}], _, _), do: :repeat
  defp decide(_, _, [{_, true}], _, _), do: :skip
  defp decide(_, _, _, _, _), do: :defer
end

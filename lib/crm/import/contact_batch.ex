defmodule Crm.Import.ContactBatch do
  @moduledoc """
  Viewer-specific evidence and independent import coverage. Only participant associations
  qualify, so this reader never uses the additional authority of a manual thread link.
  """
  import Ecto.Query
  alias Crm.Accounts.{ConnectedAccountsTable, ConnectionHistory, RetainedHistory, Sources}
  alias Crm.Calendar.{MeetingsOfRecord, MeetingsTable}
  alias Crm.Communication.ImportHistory
  alias Crm.Contracts.{Accounts, Calendar, Messages}
  alias Crm.Import.{Eligibility, EligibilityTable, Evidence, Sync}
  alias Crm.Messages.EmailsTable
  alias Crm.{Authorizer, ReadModels, Repo}
  alias EhosContract.Personal

  @spec read(map(), EhosContract.Actor.t(), DateTime.t()) :: {map(), atom()}
  def read(people, actor, now) do
    channels =
      for {channel, contract, cap} <- [
            {:mail, Messages, "crm.emails_of_record"},
            {:calendar, Calendar, "crm.meetings_of_record"}
          ],
          Authorizer.permits?(actor, contract, "record_id", [cap]),
          do: channel

    own = owned(actor)
    position = EligibilityTable.snapshot()

    results =
      for channel <- channels,
          is_integer(position),
          do: channel(channel, people, actor.subject, own, position, now)

    dates =
      Enum.reduce(results, %{}, fn {items, _}, acc ->
        Map.merge(acc, items, fn _, a, b -> latest(a, b) end)
      end)

    {dates, freshness(Enum.flat_map(results, &elem(&1, 1)))}
  end

  defp owned(actor) do
    if Authorizer.permits?(actor, Accounts, "owner_id", ["crm.connected_accounts_of_member"]) do
      Repo.all(
        from(a in "connected_accounts",
          where: a.owner_id == ^actor.subject,
          select: a.connected_account_id
        ),
        log: false
      )
    else
      []
    end
  end

  defp channel(channel, people, viewer, own, position, now) do
    candidates = candidates(channel, Map.keys(people))
    ids = Enum.uniq(own ++ Enum.map(candidates, & &1.connected_account_id))
    heads = EligibilityTable.heads(channel, ids)
    ready = for {id, {p, _}} <- heads, p <= position, do: id
    histories = ConnectionHistory.read_many(ids)

    policies =
      RetainedHistory.from_histories(
        histories,
        ConnectedAccountsTable.settings(ids),
        channel,
        viewer
      )

    sources = Sources.positions(Map.take(histories, Map.keys(policies)), channel)
    eligible = Map.take(sources, ready)

    visible =
      ImportHistory.authorized(candidates, channel, Map.take(policies, Map.keys(eligible)))
      |> current(channel)

    own_heads = heads |> Map.take(own) |> Map.take(Map.keys(eligible))

    {confirmed, verified} =
      EligibilityTable.batch(channel, visible, histories, eligible, own_heads)

    status = Sync.coverage(own, channel)
    pending = EligibilityTable.outstanding(channel, own)

    coverage =
      for id <- own, do: health(status[id], sources[id], heads[id], id in verified, id in pending)

    dates = select(channel, visible, confirmed, eligible, histories, people, now)
    {dates, coverage}
  end

  defp health(nil, _, _, _, _), do: :unavailable
  defp health(_, nil, _, _, _), do: :unavailable
  defp health(_, _, {_, _}, false, _), do: :unavailable
  defp health(_, _, _, _, true), do: :stale
  defp health(%{pending: true}, _, _, _, _), do: :stale
  defp health(%{synced: false}, _, _, _, _), do: :stale
  defp health(_, _, _, true, _), do: :current
  defp health(_, _, _, _, _), do: :unavailable

  defp freshness([]), do: :unavailable

  defp freshness(states) do
    cond do
      :stale in states -> :stale
      :unavailable in states -> :unavailable
      true -> :current
    end
  end

  defp candidates(_, []), do: []

  defp candidates(:mail, ids) do
    query = from r in "emails", where: fragment("? && ?::text[]", r.person_ids, ^ids)
    ReadModels.rows(EmailsTable.table(), query, Messages.ReadModels.Emails.Row, log: false)
  end

  defp candidates(:calendar, ids) do
    query =
      from r in "meetings",
        where: not r.canceled and fragment("? && ?::text[]", r.person_ids, ^ids)

    ReadModels.rows(MeetingsTable.table(), query, Calendar.ReadModels.Meetings.Row, log: false)
  end

  defp current(items, :mail), do: for({row, _, nil} <- items, do: row)
  defp current(items, :calendar), do: Enum.map(MeetingsOfRecord.restore(items), &elem(&1, 0))

  defp key(%{message_id: id} = item), do: {item.connected_account_id, :mail, id}
  defp key(%{calendar_event_id: id} = item), do: {item.connected_account_id, :calendar, id}

  defp select(channel, visible, confirmed, sources, histories, people, now) do
    rows = Map.new(visible, &{key(&1), &1})

    winners =
      confirmed
      |> Enum.group_by(fn {obs, _} -> key(obs) end)
      |> Enum.map(fn {_, entries} ->
        {obs, _} = Enum.max_by(entries, fn {obs, pos} -> {obs.revision_position, pos} end)
        obs
      end)

    revisions = Evidence.revisions(channel, winners, sources)
    erased = erased(Map.values(revisions) ++ visible)

    for obs <- winners,
        row = rows[key(obs)],
        row != nil,
        source = revisions[obs.revision_position],
        source != nil,
        %DateTime{} = date <- [
          instant(obs, source, row, histories[obs.connected_account_id], erased)
        ],
        not DateTime.after?(date, now),
        participant <- source.participants,
        target = people[participant.person_id],
        target != nil,
        customer?(participant, source, row, erased),
        reduce: %{} do
      acc -> Map.update(acc, target, date, &latest(&1, date))
    end
  end

  defp erased(rows) do
    subjects =
      for row <- rows,
          author = Map.get(row, :sender_id) || row.organizer_id,
          id <- [author | Enum.map(row.participants, & &1.correspondent_id)],
          uniq: true,
          do: {:correspondent, id}

    Personal.erased_among(Repo, subjects)
  end

  defp instant(%{message_id: _} = obs, source, row, history, erased) do
    if source.message_thread_id == row.message_thread_id and
         {"correspondent", source.sender_id} not in erased and
         Eligibility.verified_mail?(obs, source, history.provider),
       do: obs.exchanged_at
  end

  defp instant(
         _,
         %{full_day: false, starts_at: %DateTime{} = start, ends_at: %DateTime{} = stop} = source,
         %{canceled: false} = row,
         _,
         erased
       ) do
    if DateTime.before?(start, stop) and {"correspondent", source.organizer_id} not in erased and
         {"correspondent", row.organizer_id} not in erased,
       do: stop
  end

  defp instant(_, _, _, _, _), do: nil

  defp customer?(p, source, row, erased) do
    is_nil(p.workspace_member_id) and {"correspondent", p.correspondent_id} not in erased and
      direct?(p, source) and
      Enum.any?(
        row.participants,
        &(&1.person_id == p.person_id and &1.correspondent_id == p.correspondent_id and
            is_nil(&1.workspace_member_id) and direct?(&1, row))
      )
  end

  defp direct?(p, %{direction: :incoming} = mail),
    do: p.role == :from and p.correspondent_id == mail.sender_id

  defp direct?(p, %{direction: :outgoing}), do: p.role == :to
  defp direct?(_, %{organizer_id: _}), do: true
  defp direct?(_, _), do: false
  defp latest(a, b), do: if(DateTime.after?(a, b), do: a, else: b)
end

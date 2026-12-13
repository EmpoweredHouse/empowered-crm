defmodule Crm.Import.Eligibility do
  @moduledoc """
  Private evidence for one active directory record in the caller's snapshot.
  Select revisions before evaluating their dates. A completed replacement can
  disqualify an item even when an older observation had a valid date.
  """

  alias Crm.Accounts.RetainedHistory
  alias Crm.Calendar.MeetingsOfRecord
  alias Crm.Contracts.ImportEvidence.Events.{CalendarRevisionObserved, MailRevisionObserved}
  alias Crm.Import.{EligibilityTable, Evidence}
  alias Crm.Messages.{EmailsOfRecord, ThreadLinksTable}
  alias Crm.{Communication, ReadModels, Repo}
  alias EhosContract.{Actor, Personal}

  @spec dates(:person | :company, String.t(), Actor.t()) :: [DateTime.t()]
  def dates(kind, id, actor) do
    Communication.snapshot(fn ->
      with {:ok, %{deleted_at: nil}} <- directory(kind, id, actor),
           true <- intact?(kind, id) do
        select_dates(kind, id, actor)
      else
        _ -> []
      end
    end)
  end

  defp directory(:person, id, actor),
    do: EhosContract.call({:query, "crm.find_person"}, %{"person_id" => id}, actor: actor)

  defp directory(:company, id, actor),
    do: EhosContract.call({:query, "crm.find_company"}, %{"company_id" => id}, actor: actor)

  defp select_dates(kind, id, actor) do
    people = if kind == :person, do: [id], else: Communication.people_of(id) -- [id]
    people = Enum.filter(people, &intact?(:person, &1))
    mail = EmailsOfRecord.visible(id, actor)
    meetings = MeetingsOfRecord.visible(id, actor)

    context = %{
      people: people,
      id: id,
      field: if(kind == :person, do: :person_ids, else: :company_ids),
      threads: RetainedHistory.threads?(actor),
      now: DateTime.utc_now()
    }

    visible =
      Map.new(mail, &{{:mail, &1.message_id}, &1})
      |> Map.merge(Map.new(meetings, &{{:calendar, &1.calendar_event_id}, &1}))

    (EligibilityTable.completed(:mail, mail) ++ EligibilityTable.completed(:calendar, meetings))
    |> Enum.group_by(fn {obs, _} -> key(obs) end)
    |> Enum.flat_map(fn {key, candidates} ->
      {obs, _} =
        Enum.max_by(candidates, fn {event, completion} ->
          {event.revision_position, completion}
        end)

      with %{connected_account_id: connection} = current
           when connection == obs.connected_account_id <- visible[key],
           %{} = revision <- Evidence.revision(obs),
           %DateTime{} = date <- eligible(obs, revision, current, context),
           true <- DateTime.compare(date, context.now) != :gt do
        [date]
      else
        _ -> []
      end
    end)
    |> Enum.sort(DateTime)
  end

  defp key(%MailRevisionObserved{message_id: id}), do: {:mail, id}
  defp key(%CalendarRevisionObserved{calendar_event_id: id}), do: {:calendar, id}

  defp eligible(%MailRevisionObserved{} = obs, source, current, ctx) do
    if verified?(obs, source) and source.message_thread_id == current.message_thread_id and
         intact?(:correspondent, source.sender_id) and
         (matched?(source, current, ctx.people) or thread?(current, ctx)),
       do: obs.exchanged_at
  end

  defp eligible(
         %CalendarRevisionObserved{},
         %{full_day: false, starts_at: %DateTime{} = start, ends_at: %DateTime{} = stop} = source,
         %{canceled: false} = current,
         ctx
       ) do
    if DateTime.before?(start, stop) and intact?(:correspondent, source.organizer_id) and
         (matched?(source, current, ctx.people) or ctx.id in Map.fetch!(current, ctx.field)),
       do: stop
  end

  defp eligible(_, _, _, _), do: nil

  defp verified?(%{exchanged_at: %DateTime{}} = obs, source) do
    history = Crm.Accounts.ConnectionHistory.read(obs.connected_account_id)

    verified_mail?(obs, source, history.provider)
  end

  defp verified?(_, _), do: false

  @spec verified_mail?(struct(), struct(), atom()) :: boolean()
  def verified_mail?(%{exchanged_at: %DateTime{} = at} = obs, source, provider) do
    {provider, obs.direction, obs.provenance} in [
      {:google, :incoming, :gmail_internal_date},
      {:microsoft, :incoming, :outlook_received_date_time},
      {:microsoft, :outgoing, :outlook_sent_date_time}
    ] and
      (obs.direction == :outgoing or DateTime.compare(at, source.received_at) == :eq) and
      not DateTime.after?(at, obs.__meta__.occurred_at)
  end

  def verified_mail?(_, _, _), do: false

  defp thread?(_, %{threads: false}), do: false

  defp thread?(row, ctx) do
    links = ReadModels.get(ThreadLinksTable.table(), row.message_thread_id)
    is_map(links) and ctx.id in Map.fetch!(links, ctx.field)
  end

  defp matched?(source, current, people) do
    Enum.any?(source.participants, fn p ->
      p.person_id in people and intact?(:correspondent, p.correspondent_id) and
        Enum.any?(
          current.participants,
          &(&1.person_id == p.person_id and &1.correspondent_id == p.correspondent_id)
        )
    end)
  end

  defp intact?(kind, id), do: MapSet.size(Personal.erased_among(Repo, [{kind, id}])) == 0
end

defmodule Crm.Import.Recorder do
  @moduledoc """
  What an import writes into the log: an email or a meeting a provider gave, filtered
  (`Crm.Import.Filters`), its participants named by correspondent and matched to people
  (`Crm.Import.Matching`), recorded as `mail_sync` or `calendar_sync` with
  `EhosContract.record/3`. An email and a new meeting are keyed by their ids, so a second run
  appends nothing; a meeting's change or cancellation, which can come again, by the run.
  """

  import Ecto.Query

  alias Crm.Contracts.Calendar.Events.{MeetingCanceled, MeetingChanged, MeetingImported}
  alias Crm.Contracts.Messages.Events.EmailImported
  alias Crm.Domain.Values.{Links, MeetingParticipant, MessageParticipant}
  alias Crm.Import.{Filters, Ids, Matching}
  alias Crm.ReadModels
  alias EhosContract.Actor

  @doc "Records the emails of `messages` the account keeps; answers how many it recorded."
  @spec emails(map(), [map()], [String.t()]) :: {:ok, non_neg_integer()} | {:error, term()}
  def emails(account, messages, blocklist) do
    own = String.downcase(account.handle || "")
    people = messages |> Enum.flat_map(&handles/1) |> Matching.people()

    messages
    |> Enum.filter(&keep_email?(&1, own, blocklist, account.exclude_group_emails))
    |> Enum.reduce_while({:ok, 0}, fn message, {:ok, count} ->
      case email(account, message, own, people) do
        :ok -> {:cont, {:ok, count + 1}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc "The emails of `messages` the account keeps."
  @spec kept_emails(map(), [map()], [String.t()]) :: [map()]
  def kept_emails(account, messages, blocklist) do
    own = String.downcase(account.handle || "")
    Enum.filter(messages, &keep_email?(&1, own, blocklist, account.exclude_group_emails))
  end

  @doc "The meetings of `events` the account keeps."
  @spec kept_meetings(map(), [map()], [String.t()]) :: [map()]
  def kept_meetings(account, events, blocklist) do
    Enum.filter(events, fn event ->
      not event.cancelled and
        Filters.keep_meeting?(
          event.organizer && event.organizer.handle,
          blocklist,
          event.private,
          account.exclude_private_events == true
        )
    end)
  end

  defp keep_email?(%{from: nil}, _own, _blocklist, _exclude), do: false

  defp keep_email?(message, own, blocklist, exclude_group?) do
    others = (message |> handles()) -- [own, message.from.handle]

    Filters.keep_email?(
      message.from.handle,
      others,
      blocklist,
      exclude_group? == true,
      message.list
    )
  end

  defp handles(message),
    do: Enum.map(List.wrap(message.from) ++ message.to ++ message.cc ++ message.bcc, & &1.handle)

  defp email(account, message, own, people) do
    id = Ids.of("message", account.connected_account_id, message.provider_id)

    participants =
      Enum.map(
        [
          {:from, List.wrap(message.from)},
          {:to, message.to},
          {:cc, message.cc},
          {:bcc, message.bcc}
        ],
        fn {role, list} ->
          Enum.map(list, &participant(&1, role, own, account.owner_id, people))
        end
      )
      |> List.flatten()

    event = %EmailImported{
      message_id: id,
      message_thread_id: Ids.of("thread", account.connected_account_id, message.thread_id),
      connected_account_id: account.connected_account_id,
      direction: if(message.from.handle == own, do: :outgoing, else: :incoming),
      header_message_id: message.header_message_id,
      sender_id: Ids.correspondent(message.from.handle),
      subject: message.subject,
      text: message.text,
      received_at: message.received_at,
      participants: participants
    }

    record(Crm.Contracts.Messages, event, :mail_sync, "email:" <> id)
  end

  defp participant(address, role, own, owner, people) do
    %MessageParticipant{
      correspondent_id: Ids.correspondent(address.handle),
      role: role,
      handle: address.handle,
      display_name: address.display_name,
      person_id: people[address.handle],
      workspace_member_id: if(address.handle == own, do: owner)
    }
  end

  @doc "Records the meetings of `events` the account keeps: new, changed or cancelled."
  @spec meetings(map(), [map()], [String.t()]) :: {:ok, non_neg_integer()} | {:error, term()}
  def meetings(account, events, blocklist) do
    own = String.downcase(account.handle || "")

    people =
      events
      |> Enum.flat_map(
        &(Enum.map(&1.attendees, fn a -> a.handle end) ++
            List.wrap(&1.organizer && &1.organizer.handle))
      )
      |> Matching.people()

    run = Ecto.UUID.generate()

    Enum.reduce_while(events, {:ok, 0}, fn event, {:ok, count} ->
      case meeting(account, event, own, people, blocklist, run) do
        :ok -> {:cont, {:ok, count + 1}}
        :skipped -> {:cont, {:ok, count}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # A meeting is new once, by its id; a change or a cancellation can come again (moved back, or
  # restored and cancelled again), so it is keyed by the run that saw it, and a cancellation
  # only of a meeting that is not.
  defp meeting(account, event, own, people, blocklist, run) do
    id = Ids.of("meeting", account.connected_account_id, event.provider_id)
    known = known_meeting(id)
    organizer = event.organizer && event.organizer.handle

    cond do
      event.cancelled and known == :active ->
        record(
          Crm.Contracts.Calendar,
          %MeetingCanceled{calendar_event_id: id},
          :calendar_sync,
          "meeting-canceled:#{id}:#{run}"
        )

      event.cancelled ->
        :skipped

      not Filters.keep_meeting?(
        organizer,
        blocklist,
        event.private,
        account.exclude_private_events == true
      ) ->
        :skipped

      known == nil ->
        record(
          Crm.Contracts.Calendar,
          struct!(MeetingImported, meeting_fields(account, event, id, own, people)),
          :calendar_sync,
          "meeting:" <> id
        )

      true ->
        fields =
          account
          |> meeting_fields(event, id, own, people)
          |> Map.delete(:connected_account_id)
          |> Map.delete(:ical_uid)

        if same_meeting?(id, fields),
          do: :skipped,
          else:
            record(
              Crm.Contracts.Calendar,
              struct!(MeetingChanged, fields),
              :calendar_sync,
              "meeting-changed:#{id}:#{run}"
            )
    end
  end

  # A meeting a run sees again as the read model has it is no change: a sync's deltas carry
  # meetings whose other attendees answered, and a sync started over carries every meeting.
  defp same_meeting?(id, fields) do
    case ReadModels.get(Crm.Calendar.MeetingsTable.table(), id) do
      nil ->
        false

      stored ->
        changing = Crm.Calendar.MeetingsTable.changing()
        comparable(Map.take(stored, changing)) == comparable(Map.take(fields, changing))
    end
  end

  # As the read model and the provider both say it: times to the second, structs as maps, a
  # field with nothing in it as absent.
  defp comparable(%DateTime{} = at), do: DateTime.truncate(at, :second)
  defp comparable(%{__struct__: _} = struct), do: struct |> Map.from_struct() |> comparable()

  defp comparable(map) when is_map(map),
    do: for({k, v} <- map, v != nil, into: %{}, do: {k, comparable(v)})

  defp comparable(list) when is_list(list), do: Enum.map(list, &comparable/1)
  defp comparable(value), do: value

  defp meeting_fields(account, event, id, own, people) do
    organizer = event.organizer || %{handle: own, display_name: nil}

    attendees =
      if Enum.any?(event.attendees, &(&1.handle == organizer.handle)),
        do: event.attendees,
        else: [
          %{
            handle: organizer.handle,
            display_name: organizer.display_name,
            organizer: true,
            response_status: :accepted
          }
          | event.attendees
        ]

    %{
      calendar_event_id: id,
      connected_account_id: account.connected_account_id,
      organizer_id: Ids.correspondent(organizer.handle),
      title: event.title,
      description: event.description,
      location: event.location,
      starts_at: event.starts_at,
      ends_at: event.ends_at,
      full_day: event.full_day == true,
      ical_uid: event.ical_uid,
      conference_solution: event.conference_solution,
      conference_link:
        if(event.conference_link, do: %Links{primary_link_url: event.conference_link}),
      participants:
        for a <- attendees do
          %MeetingParticipant{
            correspondent_id: Ids.correspondent(a.handle),
            handle: a.handle,
            display_name: a.display_name,
            organizer: a.organizer == true or a.handle == organizer.handle,
            response_status: a.response_status,
            person_id: people[a.handle],
            workspace_member_id: if(a.handle == own, do: account.owner_id)
          }
        end
    }
  end

  defp known_meeting(id) do
    case ReadModels.repo().one(
           from(m in "meetings", where: m.calendar_event_id == ^id, select: m.canceled)
         ) do
      nil -> nil
      true -> :canceled
      false -> :active
    end
  end

  defp record(contract, event, actor, key) do
    case EhosContract.record(contract, event, actor: Actor.system(actor), idempotency_key: key) do
      {:ok, _receipt} -> :ok
      {:error, reason} -> {:error, {:not_recorded, reason}}
    end
  end
end

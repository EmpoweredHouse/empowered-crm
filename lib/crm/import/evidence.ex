defmodule Crm.Import.Evidence do
  @moduledoc "Attempt streams and the canonical manifest shared by the writer and replay."

  import Ecto.Query

  alias Crm.Accounts.{ConnectionHistory, Sources}
  alias Crm.Contracts.ImportEvidence

  alias Crm.Contracts.ImportEvidence.Events.{
    MailRevisionObserved,
    CalendarRevisionObserved,
    MailImportCompleted,
    CalendarImportCompleted
  }

  alias Crm.Import.{Exchange, Sync}
  alias Crm.Repo
  alias EhosContract.{Actor, Codec, Consumer, Key, Model, Store}

  @spec observe(map(), map(), struct(), pos_integer()) :: :ok | {:error, term()}
  def observe(%{import_run: run}, item, revision, position) do
    fields = Map.put(binding_fields(run), :revision_position, position)
    event = observation(run.kind, fields, item, revision)

    if is_binary(run.attempt) and Repo.in_transaction?() and Sync.current?(run) and
         not closed?(run.kind, [run.attempt]) do
      append(run, event, "revision:#{position}")
    else
      {:error, :not_connected}
    end
  end

  def observe(_, _, _, _), do: :ok

  defp observation(:mail, fields, item, revision) do
    {provenance, at} = Exchange.verified(item, revision.direction, DateTime.utc_now())

    struct!(
      MailRevisionObserved,
      Map.merge(fields, %{
        message_id: revision.message_id,
        sender_id: revision.sender_id,
        direction: revision.direction,
        provenance: provenance,
        exchanged_at: at
      })
    )
  end

  defp observation(:calendar, fields, _, revision),
    do:
      struct!(
        CalendarRevisionObserved,
        Map.put(fields, :calendar_event_id, revision.calendar_event_id)
      )

  @spec complete(map()) :: :ok | {:error, term()}
  def complete(run) do
    binding = binding_fields(run)
    {observations, closed} = attempt(run.kind, run.attempt)

    with true <- Repo.in_transaction?() and Sync.current?(run),
         [] <- closed,
         true <- Enum.all?(observations, &matches?(&1, binding)),
         true <- Enum.all?(observations, &valid_revision?(&1, run.source)),
         {count, digest} <- manifest(observations) do
      module = if run.kind == :mail, do: MailImportCompleted, else: CalendarImportCompleted

      event =
        struct!(
          module,
          Map.merge(binding, %{
            verified_source_position: run.source,
            observation_count: count,
            manifest_digest: digest
          })
        )

      append(run, event, "complete")
    else
      _ -> {:error, :invalid_manifest}
    end
  end

  # The ordered projection can lag the importer. A retry trusts only the
  # original log, including a completion the projection has not seen yet.
  @spec pending?(map(), struct(), pos_integer()) :: boolean()
  def pending?(run, revision, position) do
    {field, id} = identity(revision)

    {rows, _} =
      Store.read_query(Repo, [
        %{
          types: ["crm.import_evidence.#{run.kind}_revision_observed"],
          tags: [Key.tag(field, id), Key.tag(:connected_account_id, run.id)]
        }
      ])

    matches =
      for row <- rows,
          obs = Consumer.decode!(row),
          obs.owner_id == run.owner,
          obs.revision_position == position,
          do: obs

    matches != [] and not closed?(run.kind, Enum.map(matches, & &1.attempt_id))
  end

  defp closed?(kind, ids) do
    type = "crm.import_evidence.#{kind}_import_completed"
    streams = Enum.map(ids, &stream(kind, &1))
    Repo.exists?(from e in EhosContract.Event, where: e.type == ^type and e.stream_id in ^streams)
  end

  defp stream(:mail, id), do: Key.stream(:mail_import_attempt, [id])
  defp stream(:calendar, id), do: Key.stream(:calendar_import_attempt, [id])

  @spec late?(atom(), struct()) :: boolean()
  def late?(channel, event) do
    stream = stream(channel, event.attempt_id)
    type = "crm.import_evidence.#{channel}_import_completed"

    Repo.exists?(
      from e in EhosContract.Event,
        where:
          e.stream_id == ^stream and e.type == ^type and e.position < ^event.__meta__.position
    )
  end

  defp identity(%{message_id: id}), do: {:message_id, id}
  defp identity(%{calendar_event_id: id}), do: {:calendar_event_id, id}

  @spec revision(struct()) :: struct() | nil
  def revision(obs) do
    with %EhosContract.Event{} = event <- source_event(obs, 0), do: Consumer.decode!(event)
  end

  defp source_event(obs, source) do
    {field, id} = identity(obs)
    unit = if field == :message_id, do: :message, else: :calendar_event
    validate_source(obs, source, Store.read_stream(Repo, Key.stream(unit, [id])))
  end

  defp validate_source(obs, source, events) do
    {field, id} = identity(obs)
    unit = if field == :message_id, do: :message, else: :calendar_event

    with [first | _] <- events,
         true <-
           first.position > source and
             first.payload["connected_account_id"] == obs.connected_account_id,
         true <- first.payload[to_string(field)] == id and first.stream_version == 1,
         true <-
           first.type ==
             if(unit == :message,
               do: "crm.messages.email_imported",
               else: "crm.calendar.meeting_imported"
             ),
         event when not is_nil(event) <-
           Enum.find(events, &(&1.position == obs.revision_position)),
         true <- event.payload[to_string(field)] == id and event.schema_version == 1,
         true <- event.position < obs.__meta__.position and source?(obs, event) do
      event
    else
      _ -> nil
    end
  end

  defp source?(
         %MailRevisionObserved{direction: %EhosContract.Erased{}, sender_id: sender},
         %{
           type: "crm.messages.email_imported",
           actor: "system:mail_sync",
           payload: %{"sender_id" => sender}
         }
       ),
       do: true

  defp source?(
         %MailRevisionObserved{} = obs,
         %{type: "crm.messages.email_imported", actor: "system:mail_sync"} = event
       )
       when is_atom(obs.direction),
       do:
         event.payload["sender_id"] == obs.sender_id and
           event.payload["direction"] == Atom.to_string(obs.direction)

  defp source?(%CalendarRevisionObserved{}, %{type: type, actor: "system:calendar_sync"}),
    do:
      type in ~w(crm.calendar.meeting_imported crm.calendar.meeting_changed crm.calendar.meeting_canceled)

  defp source?(_, _), do: false

  defp valid_revision?(obs, source),
    do:
      is_integer(obs.revision_position) and
        source < obs.revision_position and source_event(obs, source) != nil

  defp binding_fields(run),
    do: %{owner_id: run.owner, connected_account_id: run.id, attempt_id: run.attempt}

  defp matches?(event, fields), do: Map.take(event, Map.keys(fields)) == fields

  defp append(run, event, suffix) do
    actor = if run.kind == :mail, do: :mail_sync, else: :calendar_sync
    key = "evidence:#{run.kind}:#{run.attempt}:#{suffix}"

    case EhosContract.record(ImportEvidence, event,
           actor: Actor.system(actor),
           idempotency_key: key
         ) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:not_recorded, reason}}
    end
  end

  defp attempt(channel, id) do
    rows = Store.read_stream(Repo, stream(channel, id))

    Consumer.decode_all!(Model.fetch(ImportEvidence), Codec.values(Crm.Domain), rows)
    |> Enum.split_while(&Map.has_key?(&1, :revision_position))
  end

  @doc "Only the first completion closes a stream, even if its manifest is invalid."
  @spec confirmed(atom(), String.t()) :: [{struct(), pos_integer()}]
  def confirmed(channel, id), do: confirmed(channel, id, :all)

  @spec confirmed(atom(), String.t(), :all | MapSet.t(pos_integer())) :: [
          {struct(), pos_integer()}
        ]
  def confirmed(channel, id, positions) do
    with {observations, [completion | _]} <- attempt(channel, id),
         connection = completion.connected_account_id,
         %{} = history <- ConnectionHistory.read(connection),
         %{position: source} <- Sources.read(connection, history, channel),
         {:ok, matching} <- verified_manifest(id, observations, completion, history, source) do
      for obs <- matching,
          positions == :all or MapSet.member?(positions, obs.__meta__.position),
          valid_revision?(obs, source),
          do: {obs, completion.__meta__.position}
    else
      _ -> []
    end
  end

  defp verified_manifest(id, observations, completion, history, source) do
    binding = Map.take(completion, [:owner_id, :connected_account_id, :attempt_id])
    matching = Enum.filter(observations, &matches?(&1, binding))

    with %{owner_id: owner, closed_at: stop} <- history,
         true <- is_integer(source) and source < completion.__meta__.position,
         true <- is_nil(stop) or completion.__meta__.position < stop,
         %{
           owner_id: ^owner,
           attempt_id: ^id,
           verified_source_position: ^source,
           observation_count: count,
           manifest_digest: digest
         } <- completion,
         {^count, ^digest} <- manifest(matching) do
      {:ok, matching}
    else
      _ -> :invalid
    end
  end

  @doc "Verify whole attempts before the caller selects any projected observations."
  @spec manifests(atom(), [String.t()], map(), map()) :: [{struct(), [struct()]}]
  def manifests(channel, ids, histories, sources) do
    streams = Map.new(ids, &{stream(channel, &1), &1})
    events = Crm.Import.Streams.read(Map.keys(streams))

    decoded =
      events
      |> Map.values()
      |> List.flatten()
      |> decode(ImportEvidence)
      |> Map.new(&{&1.__meta__.position, &1})

    for {key, rows} <- events,
        attempt = Enum.map(rows, &Map.fetch!(decoded, &1.position)),
        {observations, [completion | _]} <- [
          Enum.split_while(attempt, &Map.has_key?(&1, :revision_position))
        ],
        connection = completion.connected_account_id,
        {:ok, matching} <- [
          verified_manifest(
            streams[key],
            observations,
            completion,
            histories[connection],
            sources[connection]
          )
        ],
        do: {completion, matching}
  end

  @doc "Recover only selected exact revisions with a batch of decryption keys."
  @spec revisions(atom(), [struct()], map()) :: map()
  def revisions(channel, observations, sources) do
    {unit, contract} =
      if channel == :mail,
        do: {:message, Crm.Contracts.Messages},
        else: {:calendar_event, Crm.Contracts.Calendar}

    keys = for obs <- observations, {_, id} = identity(obs), do: Key.stream(unit, [id])
    streams = Crm.Import.Streams.read(keys)

    events =
      for obs <- observations,
          {_, id} = identity(obs),
          stream = Map.get(streams, Key.stream(unit, [id]), []),
          %EhosContract.Event{} = event <- [
            validate_source(obs, Map.fetch!(sources, obs.connected_account_id), stream)
          ],
          do: event

    events |> decode(contract) |> Map.new(&{&1.__meta__.position, &1})
  end

  defp decode(rows, contract),
    do: Consumer.decode_all!(Model.fetch(contract), Codec.values(Crm.Domain), rows)

  @spec manifest([struct()]) :: {non_neg_integer(), String.t()} | :invalid
  def manifest(events) do
    entries =
      events |> Enum.uniq_by(& &1.__meta__.position) |> Enum.sort_by(& &1.__meta__.position)

    if Enum.all?(
         entries,
         &(is_integer(&1.revision_position) and
             &1.revision_position in 1..18_446_744_073_709_551_615)
       ) do
      digest = :crypto.hash(:sha256, Enum.map(entries, &entry/1)) |> Base.encode16(case: :lower)
      {length(entries), digest}
    else
      :invalid
    end
  end

  defp entry(event) do
    {byte, id} = item(event)

    [
      <<byte>>,
      sized(event.attempt_id),
      sized(event.connected_account_id),
      sized(id),
      <<event.revision_position::64>>
    ]
  end

  defp item(%MailRevisionObserved{message_id: id}), do: {1, id}
  defp item(%CalendarRevisionObserved{calendar_event_id: id}), do: {2, id}
  defp sized(id), do: [<<byte_size(id)::32>>, id]
end

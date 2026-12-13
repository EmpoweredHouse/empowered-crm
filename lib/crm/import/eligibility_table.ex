defmodule Crm.Import.EligibilityTable do
  @moduledoc "Only opaque references persist. Sender dates remain in the sealed observation."
  use Crm.Contracts.ImportEvidence, read_model: :import_eligibility
  import Ecto.Query
  alias Crm.Import.Evidence
  alias Crm.{ReadModels, Repo}

  @subscription "crm.import_evidence:read_model:import_eligibility"

  # An unrelated mailbox or a failed batch cannot hide a valid date. A new
  # completion on this channel must be projected before any old row is used.
  defp caught_up?(channel, connections, position) do
    tags = Enum.map(connections, &EhosContract.Key.tag(:connected_account_id, &1))
    type = "crm.import_evidence.#{channel}_import_completed"

    not Repo.exists?(
      from e in EhosContract.Event,
        where:
          e.position > ^position and e.type == ^type and fragment("? && ?::text[]", e.tags, ^tags)
    )
  end

  defp table do
    %ReadModels{
      contract: Crm.Contracts.ImportEvidence,
      read_model: :import_eligibility,
      table: "import_eligibility",
      key: :observation_position,
      columns: &Map.take(&1, [:owner_id, :connected_account_id, :revision_position])
    }
  end

  @impl true
  def mail_revision_observed(event), do: observe(:mail, event)
  @impl true
  def calendar_revision_observed(event), do: observe(:calendar, event)
  @impl true
  def mail_import_completed(event), do: close(:mail, event)
  @impl true
  def calendar_import_completed(event), do: close(:calendar, event)

  defp row(channel, event, completion) do
    %{
      channel: channel,
      observation_position: event.__meta__.position,
      completion_position: completion,
      attempt_id: event.attempt_id,
      owner_id: event.owner_id,
      connected_account_id: event.connected_account_id,
      revision_position: event.revision_position,
      message_id: Map.get(event, :message_id),
      calendar_event_id: Map.get(event, :calendar_event_id)
    }
  end

  defp observe(channel, event) do
    if is_integer(event.revision_position) and Crm.Accounts.Active.intact?(event.owner_id) and
         is_nil(ReadModels.get(table(), event.__meta__.position)) and
         not Evidence.late?(channel, event) do
      ReadModels.put(table(), row(channel, event, nil))
    end

    :ok
  end

  defp close(channel, event) do
    for {obs, position} <- Evidence.confirmed(channel, event.attempt_id),
        position == event.__meta__.position do
      ReadModels.put(table(), row(channel, obs, position))
    end

    :ok
  end

  @spec completed(:mail | :calendar, [map()]) :: [{struct(), pos_integer()}]
  def completed(_, []), do: []

  def completed(channel, visible) do
    connections = Enum.uniq(Enum.map(visible, & &1.connected_account_id))
    field = if channel == :mail, do: :message_id, else: :calendar_event_id
    ids = Enum.map(visible, &Map.fetch!(&1, field))

    with %{status: "running", position: position} <-
           Repo.get(EhosContract.SubscriptionRecord, @subscription),
         true <- caught_up?(channel, connections, position) do
      lookup(connections, to_string(field), ids)
    else
      _ -> []
    end
  end

  defp lookup(connections, field, ids) do
    rows =
      ReadModels.rows(
        table(),
        from(r in "import_eligibility",
          where:
            r.connected_account_id in ^connections and
              fragment("?->>?::text", r.data, ^field) in ^ids and
              not is_nil(fragment("?->>'completion_position'", r.data))
        ),
        Row
      )

    indexed = Map.new(rows, &{&1.observation_position, Map.drop(&1, [:__struct__, :__meta__])})

    positions = MapSet.new(Map.keys(indexed))

    for {channel, id} <- Enum.uniq(Enum.map(rows, &{&1.channel, &1.attempt_id})),
        {obs, position} <- Evidence.confirmed(channel, id, positions),
        indexed[obs.__meta__.position] == row(channel, obs, position),
        do: {obs, position}
  end

  @impl true
  def forget(:workspace_member, owner) do
    Repo.delete_all(from r in "import_eligibility", where: r.owner_id == ^owner)
    :ok
  end

  # The projection contains no correspondent field. Erasure destroys the date
  # and direction in the log while preserving manifest membership for siblings.
  def forget(:correspondent, _), do: :ok

  @impl true
  def reset, do: ReadModels.reset(table())
end

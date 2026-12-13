defmodule Crm.Attachments.AttachmentsTable do
  @moduledoc """
  The read model `attachments`: one row per attachment, with the one record it is attached to.
  Direct destruction removes the claim and bytes. Parent destruction does so only for
  proven targets, in the same transaction, including claims in the trash.
  """

  use Crm.Contracts.Attachments, read_model: :attachments

  import Ecto.Query

  alias Crm.Attachments.{Attachment, FileStore, Target}
  alias Crm.ReadModels
  alias EhosContract.{Codec, Config, Event, Key, Model, Store}

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Attachments,
      read_model: :attachments,
      table: "attachments",
      key: :attachment_id,
      columns:
        &%{
          record_id: &1.record_id,
          file_id: &1.file_id,
          added_at: &1.added_at,
          deleted: &1.deleted_at != nil
        }
    }

  @impl true
  def attached(%Attached{} = event) do
    at = ReadModels.at(event)
    record_id = Enum.find_value(Attachment.targets(), &Map.get(event, &1))

    row =
      ReadModels.take(event, [:attachment_id, :file_id, :name, :content_type, :category, :size])
      |> Map.merge(%{
        record_id: record_id,
        attached_by: ReadModels.member(event),
        added_at: at,
        changed_at: at,
        deleted_at: nil
      })

    # Duplicate delivery must not reset a later rename or trash transition.
    record =
      Map.merge(table().columns.(row), %{
        attachment_id: row.attachment_id,
        data: Codec.encode(fields(), row, Codec.values(Crm.Domain)),
        target_kind: Target.column(event)
      })

    ReadModels.repo().insert_all("attachments", [record],
      on_conflict: :nothing,
      conflict_target: :attachment_id
    )

    :ok
  end

  defp fields do
    Model.fetch(Crm.Contracts.Attachments).read_models
    |> Enum.find(&(&1.name == :attachments))
    |> Map.fetch!(:fields)
  end

  @doc "The target of a current claim, including trash. This grants no access."
  @spec target(String.t()) :: Target.result() | :gone
  def target(id) do
    claims()
    |> where([a], a.attachment_id == ^id)
    |> ReadModels.repo().one()
    |> resolve()
  end

  defp claims do
    from(a in "attachments",
      select: map(a, [:attachment_id, :file_id, :record_id, :target_kind, :deleted, :data])
    )
  end

  defp resolve(nil), do: :gone

  defp resolve(%{data: data}) when not is_map(data), do: :unresolved

  defp resolve(claim) do
    with {:ok, row} <- Codec.decode(fields(), claim.data, Codec.values(Crm.Domain)),
         true <- row.attachment_id == claim.attachment_id and row.file_id == claim.file_id,
         true <- row.record_id == claim.record_id and claim.deleted == (row.deleted_at != nil) do
      evidence(claim.target_kind, row, claim)
    else
      _ -> :unresolved
    end
  end

  defp evidence(kind, row, _) when is_binary(kind), do: Target.typed(row, kind)

  defp evidence(nil, row, claim) do
    if Config.get(:store) == Store.Postgres, do: legacy_target(row, claim), else: :unresolved
  end

  # Store.read_stream/3 has no limit. Read one extra event so a truncated
  # history can never look complete. Recheck the claim in the same snapshot.
  @max_events 256
  defp legacy_target(row, claim) do
    stream = Key.stream(:attachment, [row.attachment_id])

    events =
      from(e in Event,
        join: a in "attachments",
        on: a.attachment_id == ^row.attachment_id and is_nil(a.target_kind),
        where:
          a.data == ^claim.data and a.file_id == ^row.file_id and
            a.record_id == ^row.record_id and a.deleted == ^claim.deleted,
        where: e.stream_id == ^stream,
        order_by: e.stream_version,
        limit: ^(@max_events + 1),
        select:
          struct(e, [
            :type,
            :contract,
            :schema_version,
            :stream_id,
            :stream_version,
            :payload,
            :occurred_at
          ])
      )
      |> ReadModels.repo().all()

    if length(events) > @max_events, do: :unresolved, else: Target.recover(row, events)
  end

  @impl true
  def renamed(%Renamed{} = event), do: change(event, %{name: event.name})

  @impl true
  def deleted(%Deleted{} = event), do: change(event, %{deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, %{deleted_at: nil})

  @impl true
  def destroyed(%Destroyed{} = event),
    do: drop(from(r in "attachments", where: r.attachment_id == ^event.attachment_id))

  @impl true
  def company_destroyed(event), do: drop_of(:company_id, event.company_id)
  @impl true
  def person_destroyed(event), do: drop_of(:person_id, event.person_id)
  @impl true
  def opportunity_destroyed(event), do: drop_of(:opportunity_id, event.opportunity_id)
  @impl true
  def note_destroyed(event), do: drop_of(:note_id, event.note_id)
  @impl true
  def task_destroyed(event), do: drop_of(:task_id, event.task_id)

  # No optional reset/0. Rebuilding this projection would replay byte deletion.

  # Dispatch holds the append lock. Keep typed claims in batches and cap the
  # number of history lookups independently of the size of the record.
  @batch_size 128
  @max_legacy_claims 32
  defp drop_of(kind, id) do
    candidates = from(a in claims(), where: a.record_id == ^id, lock: "FOR UPDATE")

    from(a in candidates, where: a.target_kind == ^Atom.to_string(kind))
    |> ReadModels.repo().stream(max_rows: @batch_size)
    |> Stream.chunk_every(@batch_size)
    |> Enum.each(&drop_verified(&1, kind, id))

    from(a in candidates,
      where: is_nil(a.target_kind),
      order_by: a.attachment_id,
      limit: @max_legacy_claims
    )
    |> ReadModels.repo().all()
    |> drop_verified(kind, id)
  end

  defp drop_verified(claims, kind, id) do
    ids =
      for claim <- claims, match?({:ok, ^kind, ^id, _}, resolve(claim)), do: claim.attachment_id

    if ids == [], do: :ok, else: drop(from(a in "attachments", where: a.attachment_id in ^ids))
  end

  defp drop(query) do
    # The unique file_id index makes each returned claim the sole owner.
    {_, files} = query |> select([a], a.file_id) |> ReadModels.repo().delete_all()
    FileStore.delete(files)
  end

  defp change(event, changes) do
    ReadModels.update(table(), event.attachment_id, fn row ->
      row |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

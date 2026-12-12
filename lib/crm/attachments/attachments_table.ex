defmodule Crm.Attachments.AttachmentsTable do
  @moduledoc """
  The read model `attachments`: one row per attachment, with the one record it is attached to.
  It keeps the stored files in step: an attachment destroyed for good, or one of a record
  destroyed for good, loses its row and its bytes in the transaction that destroys it.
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
    from(a in "attachments",
      where: a.attachment_id == ^id,
      select: map(a, [:attachment_id, :file_id, :record_id, :target_kind, :deleted, :data])
    )
    |> ReadModels.repo().one()
    |> resolve()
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
  def company_destroyed(event), do: drop_of(event.company_id)
  @impl true
  def person_destroyed(event), do: drop_of(event.person_id)
  @impl true
  def opportunity_destroyed(event), do: drop_of(event.opportunity_id)
  @impl true
  def note_destroyed(event), do: drop_of(event.note_id)
  @impl true
  def task_destroyed(event), do: drop_of(event.task_id)

  @impl true
  def reset, do: ReadModels.reset(table())

  defp drop_of(record_id), do: drop(from(r in "attachments", where: r.record_id == ^record_id))

  defp drop(query) do
    files = query |> select([r], r.file_id) |> ReadModels.repo().all()
    ReadModels.repo().delete_all(query)
    FileStore.delete(files)
  end

  defp change(event, changes) do
    ReadModels.update(table(), event.attachment_id, fn row ->
      row |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

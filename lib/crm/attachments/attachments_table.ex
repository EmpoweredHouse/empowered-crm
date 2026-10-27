defmodule Crm.Attachments.AttachmentsTable do
  @moduledoc """
  The read model `attachments`: one row per attachment, with the one record it is attached to.
  It keeps the stored files in step: an attachment destroyed for good, or one of a record
  destroyed for good, loses its row and its bytes in the transaction that destroys it.
  """

  use Crm.Contracts.Attachments, read_model: :attachments

  import Ecto.Query

  alias Crm.Attachments.{Attachment, FileStore}
  alias Crm.ReadModels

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

    ReadModels.put(
      table(),
      ReadModels.take(event, [:attachment_id, :file_id, :name, :content_type, :category, :size])
      |> Map.merge(%{
        record_id: record_id,
        attached_by: ReadModels.member(event),
        added_at: at,
        changed_at: at,
        deleted_at: nil
      })
    )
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

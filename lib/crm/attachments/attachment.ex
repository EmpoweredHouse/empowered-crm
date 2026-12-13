defmodule Crm.Attachments.Attachment do
  @moduledoc """
  What an attachment decides: it names one target, claims a file that is stored and no other
  attachment's, of at most 25 MB, which the host supplies (`Crm.Supplier`). A file without a
  category is `other`. The trash is the lifecycle's.
  """

  use Crm.Contracts.Attachments, aggregate: :attachment

  alias Crm.Attachments.FileStore

  @targets [:company_id, :person_id, :opportunity_id, :note_id, :task_id, :calendar_event_id]

  @impl true
  def attach_file(%AttachFile{} = command, _state) do
    cond do
      Enum.count(@targets, &Map.get(command, &1)) != 1 -> reject(:one_target)
      command.file_stored != true -> reject(:file_stored)
      command.size > FileStore.max_size() -> reject(:at_most_25_mb)
      true -> attached(command)
    end
  end

  defp attached(command) do
    emit(%Attached{
      attachment_id: command.attachment_id,
      file_id: command.file_id,
      name: command.name,
      content_type: command.content_type,
      category: command.category || :other,
      size: command.size,
      sha256: command.sha256,
      company_id: command.company_id,
      person_id: command.person_id,
      opportunity_id: command.opportunity_id,
      note_id: command.note_id,
      task_id: command.task_id,
      calendar_event_id: command.calendar_event_id
    })
  end

  @impl true
  def rename_attachment(%RenameAttachment{attachment_id: id, name: name}, _state),
    do: emit(%Renamed{attachment_id: id, name: name})

  @impl true
  def delete_attachment(%DeleteAttachment{attachment_id: id}, _state),
    do: emit(%Deleted{attachment_id: id})

  @impl true
  def restore_attachment(%RestoreAttachment{attachment_id: id}, _state),
    do: emit(%Restored{attachment_id: id})

  @impl true
  def destroy_attachment(%DestroyAttachment{attachment_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{attachment_id: id})
    else
      reject(:current_trash_period)
    end
  end

  @impl true
  def evolve(state, %Deleted{__meta__: meta}),
    do: %{state | deletion_event_id: meta.id, deleted_at: meta.occurred_at}

  def evolve(state, %Restored{}), do: %{state | deletion_event_id: nil, deleted_at: nil}
  def evolve(state, _), do: state

  @doc "The fields that name an attachment's target."
  def targets, do: @targets
end

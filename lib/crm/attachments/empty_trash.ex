defmodule Crm.Attachments.EmptyTrash do
  @moduledoc """
  Empties the trash of an attachment: one left there for its time is destroyed for good, its
  file with it. A restore cancels the wait, and deleting it again starts it over.
  """

  use Crm.Contracts.Attachments, process_manager: :empty_trash

  @impl true
  def purge(state), do: issue(%DestroyAttachment{attachment_id: state.attachment_id})
end

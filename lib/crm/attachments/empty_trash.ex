defmodule Crm.Attachments.EmptyTrash do
  @moduledoc """
  Empties the trash of an attachment: one left there for its time is destroyed for good, its
  file with it. A restore cancels the wait, and deleting it again starts it over.
  """

  use Crm.Contracts.Attachments, process_manager: :empty_trash

  @impl true
  def purge(state) do
    issue(%DestroyAttachment{
      attachment_id: state.attachment_id,
      expected_deletion_id: Map.get(state, :deletion_event_id)
    })
  end

  @impl true
  def evolve(state, %Deleted{__meta__: meta}), do: Map.put(state, :deletion_event_id, meta.id)
  def evolve(state, %Restored{}), do: Map.put(state, :deletion_event_id, nil)
  def evolve(state, _), do: state
end

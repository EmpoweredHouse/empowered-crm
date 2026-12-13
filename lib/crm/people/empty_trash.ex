defmodule Crm.People.EmptyTrash do
  @moduledoc """
  Empties the trash of a person: a person left there for its time is destroyed for good. A
  restore cancels the wait, and deleting it again starts it over (`process_manager :empty_trash`).
  """

  use Crm.Contracts.People, process_manager: :empty_trash

  @impl true
  def purge(state) do
    issue(%DestroyPerson{
      person_id: state.person_id,
      expected_deletion_id: Map.get(state, :deletion_event_id)
    })
  end

  @impl true
  def evolve(state, %Deleted{__meta__: meta}), do: Map.put(state, :deletion_event_id, meta.id)
  def evolve(state, %Restored{}), do: Map.put(state, :deletion_event_id, nil)
  def evolve(state, _), do: state
end

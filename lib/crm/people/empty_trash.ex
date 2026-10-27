defmodule Crm.People.EmptyTrash do
  @moduledoc """
  Empties the trash of a person: a person left there for its time is destroyed for good. A
  restore cancels the wait, and deleting it again starts it over (`process_manager :empty_trash`).
  """

  use Crm.Contracts.People, process_manager: :empty_trash

  @impl true
  def purge(state), do: issue(%DestroyPerson{person_id: state.person_id})
end

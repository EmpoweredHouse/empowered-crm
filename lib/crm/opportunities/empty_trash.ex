defmodule Crm.Opportunities.EmptyTrash do
  @moduledoc """
  Empties the trash of an opportunity: an opportunity left there for its time is destroyed for good. A
  restore cancels the wait, and deleting it again starts it over (`process_manager :empty_trash`).
  """

  use Crm.Contracts.Opportunities, process_manager: :empty_trash

  @impl true
  def purge(state), do: issue(%DestroyOpportunity{opportunity_id: state.opportunity_id})
end

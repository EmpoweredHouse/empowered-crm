defmodule Crm.Companies.EmptyTrash do
  @moduledoc """
  Empties the trash of a company: a company left there for its time is destroyed for good. A
  restore cancels the wait, and deleting it again starts it over (`process_manager :empty_trash`).
  """

  use Crm.Contracts.Companies, process_manager: :empty_trash

  @impl true
  def purge(state), do: issue(%DestroyCompany{company_id: state.company_id})
end

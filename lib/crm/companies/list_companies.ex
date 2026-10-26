defmodule Crm.Companies.ListCompanies do
  @moduledoc "The companies, by name: the active ones, or those in the trash."

  use Crm.Contracts.Companies, query: :list_companies

  import Ecto.Query

  alias Crm.Companies.CompaniesTable
  alias Crm.ReadModels

  @impl true
  def list_companies(%ListCompanies{in_trash: in_trash}, _ctx) do
    deleted = in_trash == true

    ReadModels.rows(
      CompaniesTable.table(),
      from(r in "companies", where: r.deleted == ^deleted, order_by: [r.name, r.company_id]),
      Row
    )
  end
end

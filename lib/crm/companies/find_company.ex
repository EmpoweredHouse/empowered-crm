defmodule Crm.Companies.FindCompany do
  @moduledoc "One company, in the trash or not."

  use Crm.Contracts.Companies, query: :find_company

  import Ecto.Query

  alias Crm.Companies.CompaniesTable
  alias Crm.ReadModels

  @impl true
  def find_company(%FindCompany{company_id: id}, _ctx),
    do:
      ReadModels.row(
        CompaniesTable.table(),
        from(r in "companies", where: r.company_id == ^id),
        Row
      )
end

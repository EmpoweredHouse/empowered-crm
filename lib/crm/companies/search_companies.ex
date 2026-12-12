defmodule Crm.Companies.CompanySearchHits do
  @moduledoc "Company search hits come from the current company rows and keep no copy."

  use Crm.Contracts.Companies, read_model: :company_search_hits

  import Ecto.Query

  @spec page(String.t(), integer() | nil) :: [Row.t()]
  def page(term, page) do
    records =
      from c in "companies",
        where: c.deleted == false and not is_nil(c.name),
        select: %{id: c.company_id, label: fragment("btrim(?)", c.name)}

    for {id, label} <- Crm.DirectorySearch.page(records, term, page),
        do: %Row{kind: :company, id: id, label: label}
  end
end

defmodule Crm.Companies.SearchCompanies do
  @moduledoc "A member's page of active companies by display name."

  use Crm.Contracts.Companies, query: :search_companies

  @impl true
  def search_companies(%SearchCompanies{term: term, page: page}, %{
        actor: %EhosContract.Actor{kind: :credential}
      }),
      do: Crm.Companies.CompanySearchHits.page(term, page)
end

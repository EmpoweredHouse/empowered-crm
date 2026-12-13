defmodule Crm.Opportunities.OpportunitySearchHits do
  @moduledoc "Search reads only the ID and name of each matching opportunity."

  use Crm.Contracts.Opportunities, read_model: :opportunity_search_hits

  import Ecto.Query

  @spec page(String.t(), integer() | nil) :: [Row.t()]
  def page(term, page) do
    records =
      from r in "opportunities",
        where: r.deleted == false,
        select: %{id: r.opportunity_id, label: fragment("btrim(?)", r.name)}

    for {id, label} <- Crm.DirectorySearch.page(records, term, page),
        do: %Row{kind: :opportunity, id: id, label: label}
  end
end

defmodule Crm.Opportunities.SearchOpportunities do
  @moduledoc "A member's page of active opportunities by name."

  use Crm.Contracts.Opportunities, query: :search_opportunities

  @impl true
  def search_opportunities(%SearchOpportunities{term: term, page: page}, %{
        actor: %EhosContract.Actor{kind: :credential}
      }),
      do: Crm.Opportunities.OpportunitySearchHits.page(term, page)
end

defmodule Crm.Opportunities.FindOpportunity do
  @moduledoc "One opportunity, in the trash or not."

  use Crm.Contracts.Opportunities, query: :find_opportunity

  import Ecto.Query

  alias Crm.Opportunities.OpportunitiesTable
  alias Crm.ReadModels

  @impl true
  def find_opportunity(%FindOpportunity{opportunity_id: id}, _ctx),
    do:
      ReadModels.row(
        OpportunitiesTable.table(),
        from(r in "opportunities", where: r.opportunity_id == ^id),
        Row
      )
end

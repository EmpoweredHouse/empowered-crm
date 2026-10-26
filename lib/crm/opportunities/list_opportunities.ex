defmodule Crm.Opportunities.ListOpportunities do
  @moduledoc "The opportunities, by name: all of them, a stage's or a company's; active or in the trash."

  use Crm.Contracts.Opportunities, query: :list_opportunities

  import Ecto.Query

  alias Crm.Opportunities.OpportunitiesTable
  alias Crm.ReadModels

  @impl true
  def list_opportunities(%ListOpportunities{} = params, _ctx) do
    deleted = params.in_trash == true

    query =
      from(r in "opportunities",
        where: r.deleted == ^deleted,
        order_by: [r.name, r.opportunity_id]
      )

    query =
      if params.stage,
        do: where(query, [r], r.stage == ^Atom.to_string(params.stage)),
        else: query

    query =
      if params.company_id, do: where(query, [r], r.company_id == ^params.company_id), else: query

    ReadModels.rows(OpportunitiesTable.table(), query, Row)
  end
end

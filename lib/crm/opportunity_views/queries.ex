defmodule Crm.OpportunityViews.List do
  @moduledoc false
  use Crm.Contracts.OpportunityViews, query: :list_opportunity_views
  @impl true
  def list_opportunity_views(p, %{actor: actor}), do: Crm.OpportunityViews.list(actor, p)
  def list_opportunity_views(_, _), do: []
end

defmodule Crm.OpportunityViews.Resolution do
  @moduledoc "The filters and all matching identities come from the same authorized snapshot."
  use Crm.Contracts.OpportunityViews, read_model: :opportunity_view_resolution
  alias Crm.{OpportunityViews, ReadModels}
  @spec resolve(struct(), String.t()) :: Row.t() | nil
  def resolve(actor, id) do
    ReadModels.consistent(fn ->
      with true <- OpportunityViews.allowed?(actor, "crm.resolve_opportunity_view"),
           %{} = row <- OpportunityViews.current(actor, id) do
        filters = Jason.decode!(row.definition)
        ids = Crm.Opportunities.OpportunitiesTable.matching_ids(filters)

        %Row{
          opportunity_view_id: id,
          author_id: row.author_id,
          definition: row.definition,
          revision: row.revision,
          opportunity_ids: ids,
          resolved_at: DateTime.utc_now()
        }
      else
        _ -> nil
      end
    end)
  end
end

defmodule Crm.OpportunityViews.Resolve do
  @moduledoc false
  use Crm.Contracts.OpportunityViews, query: :resolve_opportunity_view
  @impl true
  def resolve_opportunity_view(p, %{actor: actor}),
    do: Crm.OpportunityViews.Resolution.resolve(actor, p.opportunity_view_id)

  def resolve_opportunity_view(_, _), do: nil
end

defmodule Crm.OpportunityViews.View do
  @moduledoc "The author and current revision survive even if the personal definition is erased."
  use Crm.Contracts.OpportunityViews, aggregate: :saved_opportunity_view
  alias Crm.OpportunityViews.Definition

  @impl true
  def save_opportunity_view(c, _) do
    cond do
      is_nil(Definition.parse(c.definition)) ->
        reject(:opportunity_view_definition_safe)

      not c.definition_available ->
        reject(:opportunity_view_definition_available)

      true ->
        emit(%OpportunityViewSaved{
          opportunity_view_id: c.opportunity_view_id,
          author_id: c.author_id,
          revision: 1,
          shared: c.shared || false,
          definition: c.definition
        })
    end
  end

  @impl true
  def revise_opportunity_view(c, state) do
    cond do
      c.expected_revision != state.revision ->
        reject(:opportunity_view_revision_current)

      is_nil(Definition.parse(c.definition)) ->
        reject(:opportunity_view_definition_safe)

      not c.definition_available ->
        reject(:opportunity_view_definition_available)

      true ->
        emit(%OpportunityViewRevised{
          opportunity_view_id: c.opportunity_view_id,
          author_id: state.author_id,
          revision: state.revision + 1,
          shared: c.shared || false,
          definition: c.definition
        })
    end
  end

  @impl true
  def evolve(state, e), do: %{state | author_id: e.author_id, revision: e.revision}
end

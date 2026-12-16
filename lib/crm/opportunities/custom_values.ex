defmodule Crm.Opportunities.CustomValues do
  @moduledoc "Transactional opportunity custom value current projection."
  use Crm.Contracts.Opportunities, read_model: :opportunity_custom_values
  alias Crm.CustomValues.Store
  @table "opportunity_custom_values"
  @impl true
  def created(e), do: Store.start(@table, e.opportunity_id)
  @impl true
  def deleted(e), do: Store.delete(@table, e.opportunity_id, :opportunity)
  @impl true
  def restored(e), do: Store.restore(@table, e.opportunity_id, :opportunity)
  @impl true
  def destroyed(e), do: Store.forget(@table, e.opportunity_id)
  @impl true
  def custom_value_set(e), do: Store.set(@table, e.opportunity_id, :opportunity_custom_values, e)
  @impl true
  def custom_value_cleared(e),
    do: Store.clear(@table, e.opportunity_id, :opportunity_custom_values, e)

  @impl true
  def forget(:opportunity_custom_values, id), do: Store.forget(@table, id)
  @impl true
  def reset, do: Store.reset(@table)
end

defmodule Crm.Opportunities.ListOpportunityCustomValues do
  @moduledoc "Authorized opportunity custom value current."
  use Crm.Contracts.Opportunities, query: :list_opportunity_custom_values
  @impl true
  def list_opportunity_custom_values(params, %{actor: actor}),
    do: Crm.CustomValues.Store.read(:opportunity, :current, params, actor, Row)
end

defmodule Crm.Opportunities.CustomValueChanges do
  @moduledoc "Transactional opportunity custom value history projection."
  use Crm.Contracts.Opportunities, read_model: :opportunity_custom_value_changes
  alias Crm.CustomValues.Store
  @table "opportunity_custom_value_changes"
  @impl true
  def created(e), do: Store.start(@table, e.opportunity_id)
  @impl true
  def deleted(e), do: Store.delete(@table, e.opportunity_id, :opportunity)
  @impl true
  def restored(e), do: Store.restore(@table, e.opportunity_id, :opportunity)
  @impl true
  def destroyed(e), do: Store.forget(@table, e.opportunity_id)
  @impl true
  def custom_value_set(e), do: Store.set(@table, e.opportunity_id, :opportunity_custom_values, e)
  @impl true
  def custom_value_cleared(e),
    do: Store.clear(@table, e.opportunity_id, :opportunity_custom_values, e)

  @impl true
  def forget(:opportunity_custom_values, id), do: Store.forget(@table, id)
  @impl true
  def reset, do: Store.reset(@table)
end

defmodule Crm.Opportunities.OpportunityCustomValueHistory do
  @moduledoc "Authorized opportunity custom value history."
  use Crm.Contracts.Opportunities, query: :opportunity_custom_value_history
  @impl true
  def opportunity_custom_value_history(params, %{actor: actor}),
    do: Crm.CustomValues.Store.read(:opportunity, :history, params, actor, Row)
end

defmodule Crm.Opportunities.EraseCustomValues do
  @moduledoc "Durably erase the destroyed opportunity's custom values."
  use Crm.Contracts.Opportunities, effect: :erase_destroyed_opportunity_custom_values
  @impl true
  def destroyed(e) do
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_opportunity_custom_values)
    {:ok, _} = EhosContract.erase(:opportunity_custom_values, e.opportunity_id, actor: actor)
    :ok
  end
end

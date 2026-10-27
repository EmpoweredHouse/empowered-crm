defmodule Crm.Dashboards.EmptyTrash do
  @moduledoc """
  Empties the trash of a dashboard: one left there for its time is destroyed for good. A
  restore cancels the wait, and deleting it again starts it over.
  """

  use Crm.Contracts.Dashboards, process_manager: :empty_trash

  @impl true
  def purge(state), do: issue(%DestroyDashboard{dashboard_id: state.dashboard_id})
end

defmodule Crm.Dashboards.ListDashboards do
  @moduledoc "The dashboards, by title: the active ones, or those in the trash."

  use Crm.Contracts.Dashboards, query: :list_dashboards

  import Ecto.Query

  alias Crm.Dashboards.DashboardsTable
  alias Crm.ReadModels

  @impl true
  def list_dashboards(%ListDashboards{in_trash: in_trash}, _ctx) do
    deleted = in_trash == true

    ReadModels.rows(
      DashboardsTable.table(),
      from(r in "dashboards", where: r.deleted == ^deleted, order_by: [r.title, r.dashboard_id]),
      Row
    )
  end
end

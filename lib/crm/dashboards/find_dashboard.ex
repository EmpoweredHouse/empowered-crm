defmodule Crm.Dashboards.FindDashboard do
  @moduledoc "One dashboard, in the trash or not."

  use Crm.Contracts.Dashboards, query: :find_dashboard

  import Ecto.Query

  alias Crm.Dashboards.DashboardsTable
  alias Crm.ReadModels

  @impl true
  def find_dashboard(%FindDashboard{dashboard_id: id}, _ctx),
    do:
      ReadModels.row(
        DashboardsTable.table(),
        from(r in "dashboards", where: r.dashboard_id == ^id),
        Row
      )
end

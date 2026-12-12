defmodule Crm.Dashboards.Dashboard do
  @moduledoc """
  What a dashboard decides: each widget reads one of the CRM's lists, with parameters that list
  takes, grouped by a field it has (`Crm.Dashboards.Lists`). A dashboard without a layout has no
  widget yet. The trash is the lifecycle's.
  """

  use Crm.Contracts.Dashboards, aggregate: :dashboard

  alias Crm.Dashboards.Lists
  alias Crm.Domain.Values.Layout

  @impl true
  def create_dashboard(%CreateDashboard{} = command, _state) do
    layout = command.layout || %Layout{widgets: []}

    if known?(layout),
      do:
        emit(%Created{dashboard_id: command.dashboard_id, title: command.title, layout: layout}),
      else: reject(:known_lists)
  end

  @impl true
  def edit_dashboard(%EditDashboard{} = command, _state) do
    if known?(command.layout),
      do:
        emit(%Edited{
          dashboard_id: command.dashboard_id,
          title: command.title,
          layout: command.layout
        }),
      else: reject(:known_lists)
  end

  @impl true
  def delete_dashboard(%DeleteDashboard{dashboard_id: id}, _state),
    do: emit(%Deleted{dashboard_id: id})

  @impl true
  def restore_dashboard(%RestoreDashboard{dashboard_id: id}, _state),
    do: emit(%Restored{dashboard_id: id})

  @impl true
  def destroy_dashboard(%DestroyDashboard{dashboard_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{dashboard_id: id})
    else
      reject(:current_trash_period)
    end
  end

  @impl true
  def evolve(state, %Deleted{__meta__: meta}),
    do: %{state | deletion_event_id: meta.id, deleted_at: meta.occurred_at}

  def evolve(state, %Restored{}), do: %{state | deletion_event_id: nil, deleted_at: nil}
  def evolve(state, _), do: state

  defp known?(layout),
    do: layout |> plain() |> Map.get(:widgets, []) |> Enum.all?(&Lists.valid?(plain(&1)))

  defp plain(%{__struct__: _} = value), do: Map.from_struct(value)
  defp plain(value), do: value
end

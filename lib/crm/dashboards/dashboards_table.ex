defmodule Crm.Dashboards.DashboardsTable do
  @moduledoc "The read model `dashboards`: one row per dashboard, its widgets in its layout."

  use Crm.Contracts.Dashboards, read_model: :dashboards

  alias Crm.ReadModels

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Dashboards,
      read_model: :dashboards,
      table: "dashboards",
      key: :dashboard_id,
      columns: &%{title: &1.title, deleted: &1.deleted_at != nil}
    }

  @impl true
  def created(%Created{} = event) do
    at = ReadModels.at(event)

    ReadModels.put(
      table(),
      ReadModels.take(event, [:dashboard_id, :title, :layout])
      |> Map.merge(%{
        created_by: ReadModels.member(event),
        added_at: at,
        changed_at: at,
        deleted_at: nil
      })
    )
  end

  @impl true
  def edited(%Edited{} = event),
    do: change(event, %{title: event.title, layout: event.layout})

  @impl true
  def deleted(%Deleted{} = event), do: change(event, %{deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, %{deleted_at: nil})

  @impl true
  def destroyed(%Destroyed{} = event), do: ReadModels.delete(table(), event.dashboard_id)

  @impl true
  def reset, do: ReadModels.reset(table())

  defp change(event, changes) do
    ReadModels.update(table(), event.dashboard_id, fn row ->
      row |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

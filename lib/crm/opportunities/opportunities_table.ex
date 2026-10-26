defmodule Crm.Opportunities.OpportunitiesTable do
  @moduledoc "The read model `opportunities`: one row per opportunity, as Twenty's table holds it."

  use Crm.Contracts.Opportunities, read_model: :opportunities

  alias Crm.Opportunities.Opportunity
  alias Crm.ReadModels

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Opportunities,
      read_model: :opportunities,
      table: "opportunities",
      key: :opportunity_id,
      columns: &columns/1
    }

  defp columns(row),
    do: %{
      name: row.name,
      stage: Atom.to_string(row.stage),
      company_id: row.company_id,
      point_of_contact_id: row.point_of_contact_id,
      owner_id: row.owner_id,
      deleted: row.deleted_at != nil
    }

  @impl true
  def created(%Created{} = event) do
    at = ReadModels.at(event)

    ReadModels.put(
      table(),
      ReadModels.take(event, [:opportunity_id, :stage, :owner_id | Opportunity.details()])
      |> Map.merge(%{added_at: at, changed_at: at, deleted_at: nil})
    )
  end

  @impl true
  def details_changed(%DetailsChanged{} = event),
    do: change(event, ReadModels.take(event, Opportunity.details()))

  @impl true
  def stage_changed(%StageChanged{} = event), do: change(event, %{stage: event.stage})

  @impl true
  def owner_assigned(%OwnerAssigned{} = event), do: change(event, %{owner_id: event.owner_id})

  @impl true
  def deleted(%Deleted{} = event), do: change(event, %{deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, %{deleted_at: nil})

  @impl true
  def reset, do: ReadModels.reset(table())

  defp change(event, changes) do
    ReadModels.update(table(), event.opportunity_id, fn row ->
      row |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

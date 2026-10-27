defmodule Crm.Workflows.VersionsTable do
  @moduledoc "The read model `versions`: each version's trigger, steps and status."

  use Crm.Contracts.Workflows, read_model: :versions

  alias Crm.ReadModels
  alias Crm.Workflows.Tables

  @impl true
  def drafted(%Drafted{} = e) do
    at = ReadModels.at(e)

    ReadModels.put(Tables.versions(), %{
      version_id: e.version_id,
      workflow_id: e.workflow_id,
      trigger: e.trigger,
      steps: e.steps,
      status: "draft",
      added_at: at,
      changed_at: at
    })
  end

  @impl true
  def edited(%Edited{} = e), do: change(e, %{trigger: e.trigger, steps: e.steps})
  @impl true
  def activated(%Activated{} = e), do: change(e, %{status: "active"})
  @impl true
  def deactivated(%Deactivated{} = e), do: change(e, %{status: "deactivated"})
  @impl true
  def archived(%Archived{} = e), do: change(e, %{status: "archived"})

  @impl true
  def reset, do: ReadModels.reset(Tables.versions())

  defp change(e, changes),
    do:
      ReadModels.update(
        Tables.versions(),
        e.version_id,
        &(&1 |> Map.merge(changes) |> Map.put(:changed_at, ReadModels.at(e)))
      )
end

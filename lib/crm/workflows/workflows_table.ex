defmodule Crm.Workflows.WorkflowsTable do
  @moduledoc "The read model `workflows`: each workflow, its versions, and which is active."

  use Crm.Contracts.Workflows, read_model: :workflows

  alias Crm.ReadModels
  alias Crm.Workflows.Tables

  @impl true
  def created(%Created{} = e),
    do:
      ReadModels.put(Tables.workflows(), %{
        workflow_id: e.workflow_id,
        name: e.name,
        active_version_id: nil,
        last_active_version_id: nil,
        version_ids: [],
        added_at: ReadModels.at(e)
      })

  @impl true
  def renamed(%Renamed{} = e),
    do: ReadModels.update(Tables.workflows(), e.workflow_id, &%{&1 | name: e.name})

  @impl true
  def drafted(%Drafted{} = e),
    do:
      ReadModels.update(
        Tables.workflows(),
        e.workflow_id,
        &%{&1 | version_ids: [e.version_id | &1.version_ids]}
      )

  @impl true
  def activated(%Activated{} = e),
    do:
      of_version(
        e.version_id,
        &%{&1 | active_version_id: e.version_id, last_active_version_id: e.version_id}
      )

  @impl true
  def deactivated(%Deactivated{} = e),
    do:
      of_version(
        e.version_id,
        &if(&1.active_version_id == e.version_id, do: %{&1 | active_version_id: nil}, else: &1)
      )

  @impl true
  def reset, do: ReadModels.reset(Tables.workflows())

  defp of_version(version_id, fun) do
    case ReadModels.get(Tables.versions(), version_id) do
      %{workflow_id: workflow} -> ReadModels.update(Tables.workflows(), workflow, fun)
      nil -> :ok
    end
  end
end

defmodule Crm.Workflows.Workflow do
  @moduledoc "What a workflow decides: it is triggered only with an active version, which the host supplies."

  use Crm.Contracts.Workflows, aggregate: :workflow

  @impl true
  def create_workflow(%CreateWorkflow{workflow_id: id, name: name}, _state),
    do: emit(%Created{workflow_id: id, name: name})

  @impl true
  def rename_workflow(%RenameWorkflow{workflow_id: id, name: name}, _state),
    do: emit(%Renamed{workflow_id: id, name: name})

  @impl true
  def trigger_workflow(%TriggerWorkflow{version_id: nil}, _state),
    do: reject(:only_an_active_workflow)

  def trigger_workflow(%TriggerWorkflow{} = c, _state),
    do:
      emit(%Triggered{
        workflow_id: c.workflow_id,
        version_id: c.version_id,
        record_id: c.record_id,
        payload: c.payload
      })
end

defmodule Crm.Workflows.StartTriggeredRun do
  @moduledoc """
  Starts a run when a member or a webhook triggers a workflow: the runner's job, keyed by the
  trigger's event, so a second delivery starts nothing more.
  """

  use Crm.Contracts.Workflows, effect: :start_triggered_run

  @impl true
  def triggered(%Triggered{} = e) do
    Crm.Workflows.Runner.start(%{
      run_id: Crm.Workflows.Runner.run_id("triggered", e.__meta__.id),
      workflow_id: e.workflow_id,
      version_id: e.version_id,
      trigger: if(e.payload, do: "webhook", else: "manual"),
      record_id: e.record_id,
      payload: e.payload
    })

    :ok
  end
end

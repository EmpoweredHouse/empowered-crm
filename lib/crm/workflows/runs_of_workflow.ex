defmodule Crm.Workflows.RunsOfWorkflow do
  @moduledoc "A workflow's runs, newest first."

  use Crm.Contracts.Workflows, query: :runs_of_workflow

  import Ecto.Query

  @impl true
  def runs_of_workflow(%RunsOfWorkflow{workflow_id: id}, _ctx),
    do:
      Crm.ReadModels.rows(
        Crm.Workflows.Tables.runs(),
        from(r in "workflow_runs",
          where: r.workflow_id == ^id,
          order_by: [desc: r.started_at, desc: r.run_id]
        ),
        Row
      )
end

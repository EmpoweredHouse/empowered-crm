defmodule Crm.Workflows.FindWorkflow do
  @moduledoc "One workflow."

  use Crm.Contracts.Workflows, query: :find_workflow

  import Ecto.Query

  @impl true
  def find_workflow(%FindWorkflow{workflow_id: id}, _ctx),
    do:
      Crm.ReadModels.row(
        Crm.Workflows.Tables.workflows(),
        from(r in "workflows", where: r.workflow_id == ^id),
        Row
      )
end

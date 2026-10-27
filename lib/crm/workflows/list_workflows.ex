defmodule Crm.Workflows.ListWorkflows do
  @moduledoc "The workflows, by name."

  use Crm.Contracts.Workflows, query: :list_workflows

  import Ecto.Query

  @impl true
  def list_workflows(_query, _ctx),
    do:
      Crm.ReadModels.rows(
        Crm.Workflows.Tables.workflows(),
        from(r in "workflows", order_by: [r.name, r.workflow_id]),
        Row
      )
end

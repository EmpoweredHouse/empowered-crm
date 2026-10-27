defmodule Crm.Workflows.VersionsOfWorkflow do
  @moduledoc "A workflow's versions, newest first."

  use Crm.Contracts.Workflows, query: :versions_of_workflow

  import Ecto.Query

  @impl true
  def versions_of_workflow(%VersionsOfWorkflow{workflow_id: id}, _ctx),
    do:
      Crm.ReadModels.rows(
        Crm.Workflows.Tables.versions(),
        from(r in "workflow_versions",
          where: r.workflow_id == ^id,
          order_by: [desc: r.added_at, desc: r.version_id]
        ),
        Row
      )
end

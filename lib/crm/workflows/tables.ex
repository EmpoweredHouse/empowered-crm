defmodule Crm.Workflows.Tables do
  @moduledoc "Where the read models of `crm.workflows` keep their rows."

  alias Crm.ReadModels

  @doc false
  def workflows,
    do: %ReadModels{
      contract: Crm.Contracts.Workflows,
      read_model: :workflows,
      table: "workflows",
      key: :workflow_id,
      columns: &%{name: &1.name}
    }

  @doc false
  def versions,
    do: %ReadModels{
      contract: Crm.Contracts.Workflows,
      read_model: :versions,
      table: "workflow_versions",
      key: :version_id,
      columns: &%{workflow_id: &1.workflow_id, status: &1.status, added_at: &1.added_at}
    }

  @doc false
  def runs,
    do: %ReadModels{
      contract: Crm.Contracts.Workflows,
      read_model: :runs,
      table: "workflow_runs",
      key: :run_id,
      columns: &%{workflow_id: &1.workflow_id, started_at: &1.started_at}
    }
end

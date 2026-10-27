defmodule Crm.Workflows.PutPreviousAside do
  @moduledoc "Activating a version puts the workflow's previous active version aside."

  use Crm.Contracts.Workflows, policy: :put_previous_aside

  @impl true
  def activated(%Activated{previous_version_id: nil}), do: issue([])

  def activated(%Activated{previous_version_id: previous, version_id: id}) when previous != id,
    do: issue(%DeactivateWorkflow{version_id: previous})

  def activated(%Activated{}), do: issue([])
end

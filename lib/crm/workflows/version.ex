defmodule Crm.Workflows.Version do
  @moduledoc """
  What a version decides: its steps call only what a workflow may (`Crm.Workflows.Steps`), and
  it is activated from a draft, or, put aside, only when it is the workflow's version last active,
  which the host supplies with the version active before it.
  """

  use Crm.Contracts.Workflows, aggregate: :version

  alias Crm.Workflows.Steps

  @impl true
  def draft_version(%DraftVersion{} = c, _state) do
    if Steps.valid?(c.steps),
      do:
        emit(%Drafted{
          version_id: c.version_id,
          workflow_id: c.workflow_id,
          trigger: c.trigger,
          steps: c.steps
        }),
      else: reject(:known_steps)
  end

  @impl true
  def edit_version(%EditVersion{} = c, _state) do
    if Steps.valid?(c.steps),
      do: emit(%Edited{version_id: c.version_id, trigger: c.trigger, steps: c.steps}),
      else: reject(:known_steps)
  end

  @impl true
  def activate_workflow(%ActivateWorkflow{} = c, %State{} = state) do
    if state.never_active or c.last_active,
      do: emit(%Activated{version_id: c.version_id, previous_version_id: c.previous_version_id}),
      else: reject(:activation_rule)
  end

  @impl true
  def deactivate_workflow(%DeactivateWorkflow{version_id: id}, _state),
    do: emit(%Deactivated{version_id: id})

  @impl true
  def archive_version(%ArchiveVersion{version_id: id}, _state),
    do: emit(%Archived{version_id: id})

  @impl true
  def evolve(state, %Activated{}), do: %{state | never_active: false}
  def evolve(state, _event), do: state
end

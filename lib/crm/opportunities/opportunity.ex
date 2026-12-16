defmodule Crm.Opportunities.Opportunity do
  @moduledoc """
  What an opportunity decides: it starts new unless told otherwise, and it moves only to a stage
  it is not in. The trash is the lifecycle's.
  """

  use Crm.Contracts.Opportunities, aggregate: :opportunity

  @details [:name, :amount, :close_date, :company_id, :point_of_contact_id]

  @impl true
  def create_opportunity(%CreateOpportunity{} = command, _state) do
    emit(%Created{
      opportunity_id: command.opportunity_id,
      name: command.name,
      amount: command.amount,
      close_date: command.close_date,
      stage: command.stage || :new,
      company_id: command.company_id,
      point_of_contact_id: command.point_of_contact_id,
      owner_id: command.owner_id
    })
  end

  @impl true
  def edit_opportunity(%EditOpportunity{} = command, _state) do
    emit(%DetailsChanged{
      opportunity_id: command.opportunity_id,
      name: command.name,
      amount: command.amount,
      close_date: command.close_date,
      company_id: command.company_id,
      point_of_contact_id: command.point_of_contact_id
    })
  end

  @impl true
  def move_opportunity(%MoveOpportunity{stage: stage}, %State{stage: stage}),
    do: reject(:another_stage)

  def move_opportunity(%MoveOpportunity{opportunity_id: id, stage: stage}, %State{stage: from}),
    do: emit(%StageChanged{opportunity_id: id, stage: stage, previous_stage: from})

  @impl true
  def assign_opportunity_owner(%AssignOpportunityOwner{opportunity_id: id, owner_id: owner}, _),
    do: emit(%OwnerAssigned{opportunity_id: id, owner_id: owner})

  @impl true
  def delete_opportunity(%DeleteOpportunity{opportunity_id: id}, _state),
    do: emit(%Deleted{opportunity_id: id})

  @impl true
  def restore_opportunity(%RestoreOpportunity{opportunity_id: id}, _state),
    do: emit(%Restored{opportunity_id: id})

  @impl true
  def destroy_opportunity(%DestroyOpportunity{opportunity_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{opportunity_id: id})
    else
      reject(:current_trash_period)
    end
  end

  @impl true
  def evolve(state, %Created{stage: stage}), do: %{state | stage: stage}
  def evolve(state, %StageChanged{stage: stage}), do: %{state | stage: stage}

  def evolve(state, %Deleted{__meta__: meta}),
    do: %{state | deletion_event_id: meta.id, deleted_at: meta.occurred_at}

  def evolve(state, %Restored{}), do: %{state | deletion_event_id: nil, deleted_at: nil}
  def evolve(state, _), do: state

  @doc false
  def details, do: @details

  @impl true
  def set_opportunity_custom_value(%{field_available: false}, _),
    do: reject(:opportunity_custom_field_available)

  def set_opportunity_custom_value(%{field_version_current: false}, _),
    do: reject(:opportunity_custom_field_version_current)

  def set_opportunity_custom_value(%{revision_current: false}, _),
    do: reject(:opportunity_custom_value_revision_current)

  def set_opportunity_custom_value(%{value_valid: false}, _),
    do: reject(:opportunity_custom_value_valid)

  def set_opportunity_custom_value(c, _) do
    emit(%CustomValueSet{
      opportunity_id: c.opportunity_id,
      subject_id: c.subject_id,
      field_id: c.field_id,
      field_version: c.expected_field_version,
      revision: c.expected_revision + 1,
      lifecycle_revision: c.expected_lifecycle_revision,
      value_json: c.value_json
    })
  end

  @impl true
  def clear_opportunity_custom_value(%{field_available: false}, _),
    do: reject(:opportunity_custom_field_available)

  def clear_opportunity_custom_value(%{field_version_current: false}, _),
    do: reject(:opportunity_custom_field_version_current)

  def clear_opportunity_custom_value(%{revision_current: false}, _),
    do: reject(:opportunity_custom_value_revision_current)

  def clear_opportunity_custom_value(%{value_present: false}, _),
    do: reject(:opportunity_custom_value_present)

  def clear_opportunity_custom_value(c, _) do
    emit(%CustomValueCleared{
      opportunity_id: c.opportunity_id,
      subject_id: c.subject_id,
      field_id: c.field_id,
      field_version: c.expected_field_version,
      revision: c.expected_revision + 1,
      lifecycle_revision: c.expected_lifecycle_revision
    })
  end
end

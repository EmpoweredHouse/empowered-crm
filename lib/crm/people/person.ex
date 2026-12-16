defmodule Crm.People.Person do
  @moduledoc """
  What a person decides: each command emits its one event, sealed with the person's own key, and
  a person is refused a primary email another person has, which the host supplies as
  `email_in_use` (`Crm.Supplier`). The trash is the lifecycle's.
  """

  use Crm.Contracts.People, aggregate: :person

  @details [:name, :emails, :phones, :job_title, :linkedin_link]

  @impl true
  def add_person(%AddPerson{email_in_use: true}, _state), do: reject(:one_person_per_email)

  def add_person(%AddPerson{person_id: id} = command, _state) do
    emit(%Added{
      person_id: id,
      subject_id: id,
      name: command.name,
      emails: command.emails,
      phones: command.phones,
      job_title: command.job_title,
      linkedin_link: command.linkedin_link,
      company_id: command.company_id
    })
  end

  @impl true
  def edit_person(%EditPerson{email_in_use: true}, _state), do: reject(:one_person_per_email)

  def edit_person(%EditPerson{person_id: id} = command, _state) do
    emit(%DetailsChanged{
      person_id: id,
      subject_id: id,
      name: command.name,
      emails: command.emails,
      phones: command.phones,
      job_title: command.job_title,
      linkedin_link: command.linkedin_link
    })
  end

  @impl true
  def move_person_to_company(%MovePersonToCompany{person_id: id, company_id: company}, _state),
    do: emit(%CompanyChanged{person_id: id, company_id: company})

  @impl true
  def claim_person_ownership(%ClaimPersonOwnership{person_unowned: true} = command, _state),
    do: emit(%OwnershipClaimed{person_id: command.person_id, owner_id: command.owner_id})

  def claim_person_ownership(_, _state), do: reject(:only_an_unowned_person)

  @impl true
  def release_person_ownership(%ReleasePersonOwnership{owns_person: true} = command, _state),
    do: emit(%OwnershipReleased{person_id: command.person_id, owner_id: command.owner_id})

  def release_person_ownership(_, _state), do: reject(:only_the_person_owner)

  @impl true
  def delete_person(%DeletePerson{person_id: id}, _state), do: emit(%Deleted{person_id: id})

  @impl true
  def restore_person(%RestorePerson{person_id: id}, _state), do: emit(%Restored{person_id: id})

  @impl true
  def destroy_person(%DestroyPerson{person_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{person_id: id})
    else
      reject(:current_trash_period)
    end
  end

  @impl true
  def evolve(state, %Deleted{__meta__: meta}),
    do: %{state | deletion_event_id: meta.id, deleted_at: meta.occurred_at}

  def evolve(state, %Restored{}), do: %{state | deletion_event_id: nil, deleted_at: nil}
  def evolve(state, _), do: state

  @doc false
  def details, do: @details

  @impl true
  def set_person_custom_value(%{field_available: false}, _),
    do: reject(:person_custom_field_available)

  def set_person_custom_value(%{field_version_current: false}, _),
    do: reject(:person_custom_field_version_current)

  def set_person_custom_value(%{revision_current: false}, _),
    do: reject(:person_custom_value_revision_current)

  def set_person_custom_value(%{value_valid: false}, _), do: reject(:person_custom_value_valid)

  def set_person_custom_value(c, _) do
    emit(%CustomValueSet{
      person_id: c.person_id,
      subject_id: c.subject_id,
      field_id: c.field_id,
      field_version: c.expected_field_version,
      revision: c.expected_revision + 1,
      lifecycle_revision: c.expected_lifecycle_revision,
      value_json: c.value_json
    })
  end

  @impl true
  def clear_person_custom_value(%{field_available: false}, _),
    do: reject(:person_custom_field_available)

  def clear_person_custom_value(%{field_version_current: false}, _),
    do: reject(:person_custom_field_version_current)

  def clear_person_custom_value(%{revision_current: false}, _),
    do: reject(:person_custom_value_revision_current)

  def clear_person_custom_value(%{value_present: false}, _),
    do: reject(:person_custom_value_present)

  def clear_person_custom_value(c, _) do
    emit(%CustomValueCleared{
      person_id: c.person_id,
      subject_id: c.subject_id,
      field_id: c.field_id,
      field_version: c.expected_field_version,
      revision: c.expected_revision + 1,
      lifecycle_revision: c.expected_lifecycle_revision
    })
  end
end

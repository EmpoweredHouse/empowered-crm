defmodule Crm.Companies.Company do
  @moduledoc """
  What a company decides: each command emits its one event, and a company is refused a domain
  another company has, which the host supplies as `domain_in_use` (`Crm.Supplier`). The trash
  is the lifecycle's, which dispatch holds before the decision.
  """

  use Crm.Contracts.Companies, aggregate: :company

  @details [:name, :domain_name, :address, :linkedin_link, :annual_revenue]

  @impl true
  def add_company(%AddCompany{domain_in_use: true}, _state), do: reject(:one_company_per_domain)

  def add_company(%AddCompany{} = command, _state) do
    emit(%Added{
      company_id: command.company_id,
      name: command.name,
      domain_name: command.domain_name,
      address: command.address,
      linkedin_link: command.linkedin_link,
      annual_revenue: command.annual_revenue,
      account_owner_id: command.account_owner_id
    })
  end

  @impl true
  def edit_company(%EditCompany{domain_in_use: true}, _state), do: reject(:one_company_per_domain)

  def edit_company(%EditCompany{} = command, _state) do
    emit(%DetailsChanged{
      company_id: command.company_id,
      name: command.name,
      domain_name: command.domain_name,
      address: command.address,
      linkedin_link: command.linkedin_link,
      annual_revenue: command.annual_revenue
    })
  end

  @impl true
  def set_company_icp(%{revision_current: false}, _),
    do: reject(:company_qualification_revision_current)

  def set_company_icp(c, _), do: emit(%CompanyIcpSet{company_id: c.company_id, icp: c.icp})

  @impl true
  def clear_company_icp(%{revision_current: false}, _),
    do: reject(:company_qualification_revision_current)

  def clear_company_icp(%{value_present: false}, _), do: reject(:company_qualification_present)
  def clear_company_icp(c, _), do: emit(%CompanyIcpCleared{company_id: c.company_id})

  @impl true
  def set_company_employee_count(%{revision_current: false}, _),
    do: reject(:company_qualification_revision_current)

  def set_company_employee_count(%{employee_count: count}, _)
      when count not in 0..9_223_372_036_854_775_807, do: reject(:valid_company_employee_count)

  def set_company_employee_count(c, _),
    do: emit(%CompanyEmployeeCountSet{company_id: c.company_id, employee_count: c.employee_count})

  @impl true
  def clear_company_employee_count(%{revision_current: false}, _),
    do: reject(:company_qualification_revision_current)

  def clear_company_employee_count(%{value_present: false}, _),
    do: reject(:company_qualification_present)

  def clear_company_employee_count(c, _),
    do: emit(%CompanyEmployeeCountCleared{company_id: c.company_id})

  @impl true
  def set_company_industry(%{revision_current: false}, _),
    do: reject(:company_qualification_revision_current)

  def set_company_industry(%{tree_current: false}, _), do: reject(:company_industry_tree_current)

  def set_company_industry(%{industry_available: false}, _),
    do: reject(:company_industry_available)

  def set_company_industry(c, _),
    do: emit(%CompanyIndustrySet{company_id: c.company_id, industry_id: c.industry_id})

  @impl true
  def clear_company_industry(%{revision_current: false}, _),
    do: reject(:company_qualification_revision_current)

  def clear_company_industry(%{value_present: false}, _),
    do: reject(:company_qualification_present)

  def clear_company_industry(c, _), do: emit(%CompanyIndustryCleared{company_id: c.company_id})

  @impl true
  def assign_account_owner(%AssignAccountOwner{} = command, _state),
    do:
      emit(%AccountOwnerAssigned{
        company_id: command.company_id,
        account_owner_id: command.account_owner_id
      })

  @impl true
  def select_main_contact(%SelectMainContact{revision_current: false}, _state),
    do: reject(:main_contact_revision_is_current)

  def select_main_contact(%SelectMainContact{eligible_employee: false}, _state),
    do: reject(:main_contact_is_active_employee)

  def select_main_contact(%SelectMainContact{} = command, _state),
    do: emit(%MainContactSelected{company_id: command.company_id, person_id: command.person_id})

  @impl true
  def clear_main_contact(%ClearMainContact{revision_current: false}, _state),
    do: reject(:main_contact_revision_is_current)

  def clear_main_contact(%ClearMainContact{contact_present: false}, _state),
    do: reject(:main_contact_is_present)

  def clear_main_contact(%ClearMainContact{company_id: id}, _state),
    do: emit(%MainContactCleared{company_id: id})

  @impl true
  def set_account_brief(%SetAccountBrief{revision_current: false}, _),
    do: reject(:current_account_field_revision)

  def set_account_brief(%SetAccountBrief{company_id: id, brief: brief}, _) do
    if String.valid?(brief) and String.length(brief) <= 2000 do
      emit(%AccountBriefChanged{company_id: id, subject_id: id, brief: brief})
    else
      reject(:valid_account_brief)
    end
  end

  @impl true
  def set_account_rating(%SetAccountRating{revision_current: false}, _),
    do: reject(:current_account_field_revision)

  def set_account_rating(%SetAccountRating{company_id: id, rating: rating}, _)
      when rating in 1..5,
      do: emit(%AccountRated{company_id: id, rating: rating})

  def set_account_rating(%SetAccountRating{}, _), do: reject(:valid_account_rating)

  @impl true
  def clear_account_rating(%ClearAccountRating{revision_current: false}, _),
    do: reject(:current_account_field_revision)

  def clear_account_rating(%ClearAccountRating{company_id: id}, _),
    do: emit(%AccountRatingCleared{company_id: id})

  @impl true
  def set_account_tags(%SetAccountTags{revision_current: false}, _),
    do: reject(:current_account_field_revision)

  def set_account_tags(%SetAccountTags{company_id: id, tags: labels}, _) do
    trimmed = Enum.map(labels, &String.trim/1)

    with true <- Enum.all?(trimmed, &(String.valid?(&1) and String.length(&1) in 1..40)),
         tags = Enum.uniq_by(trimmed, &(&1 |> String.normalize(:nfc) |> :string.casefold())),
         true <- length(tags) <= 20 do
      emit(%AccountTagsChanged{company_id: id, subject_id: id, tags: tags})
    else
      false -> reject(:valid_account_tags)
    end
  end

  @impl true
  def delete_company(%DeleteCompany{company_id: id}, _state), do: emit(%Deleted{company_id: id})

  @impl true
  def restore_company(%RestoreCompany{company_id: id}, _state),
    do: emit(%Restored{company_id: id})

  @impl true
  def destroy_company(%DestroyCompany{company_id: id} = command, state) do
    if Crm.TrashPeriod.permits?(command, state) do
      emit(%Destroyed{company_id: id})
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
  def set_company_custom_value(%{field_available: false}, _),
    do: reject(:company_custom_field_available)

  def set_company_custom_value(%{field_version_current: false}, _),
    do: reject(:company_custom_field_version_current)

  def set_company_custom_value(%{revision_current: false}, _),
    do: reject(:company_custom_value_revision_current)

  def set_company_custom_value(%{value_valid: false}, _), do: reject(:company_custom_value_valid)

  def set_company_custom_value(c, _) do
    emit(%CustomValueSet{
      company_id: c.company_id,
      subject_id: c.subject_id,
      field_id: c.field_id,
      field_version: c.expected_field_version,
      revision: c.expected_revision + 1,
      lifecycle_revision: c.expected_lifecycle_revision,
      value_json: c.value_json
    })
  end

  @impl true
  def clear_company_custom_value(%{field_available: false}, _),
    do: reject(:company_custom_field_available)

  def clear_company_custom_value(%{field_version_current: false}, _),
    do: reject(:company_custom_field_version_current)

  def clear_company_custom_value(%{revision_current: false}, _),
    do: reject(:company_custom_value_revision_current)

  def clear_company_custom_value(%{value_present: false}, _),
    do: reject(:company_custom_value_present)

  def clear_company_custom_value(c, _) do
    emit(%CustomValueCleared{
      company_id: c.company_id,
      subject_id: c.subject_id,
      field_id: c.field_id,
      field_version: c.expected_field_version,
      revision: c.expected_revision + 1,
      lifecycle_revision: c.expected_lifecycle_revision
    })
  end
end

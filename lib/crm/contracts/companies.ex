defmodule Crm.Contracts.Companies do
  @moduledoc """
  The companies the business has or wants a relationship with: Twenty's Company. A member adds
  one, changes its details, gives it an account owner, and deletes it to the trash, from where it
  is restored. Two companies never share a domain.

  Before brief or tag entry, warn against personal details, secrets and private correspondence.
  The decision sets subject_id to the company's own id. Edits and clears leave earlier text
  recoverable under that company's account context key until permanent destruction triggers
  key erasure. Trash and restoration retain the key. Erasing a person leaves this text alone.
  Audit metadata and numeric rating history survive company destruction.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.companies"

  consumes(
    Crm.Contracts.People,
    [:added, :company_changed, :deleted, :restored, :destroyed],
    as: [
      added: :person_added,
      company_changed: :person_company_changed,
      deleted: :person_deleted,
      restored: :person_restored,
      destroyed: :person_destroyed
    ]
  )

  aggregate :company, "Company" do
    identity(:company_id, generated: :uuid)

    lifecycle do
      status(:active, "Active")
      status(:deleted, "In the trash")
      status(:destroyed, "Destroyed for good", final: true)
      initial(:active, on: :added)
      transition(:active, :deleted, :deleted)
      transition(:deleted, :restored, :active)
      transition(:deleted, :destroyed, :destroyed)
    end

    state do
      field(:deletion_event_id, :id, optional: true)
      field(:deleted_at, :timestamp, optional: true)
    end

    invariant(
      :current_trash_period,
      "Automatic destruction requires the current deletion event and 30 full days in the trash"
    )

    invariant(:only_an_active_company, "A company in the trash is not changed")
    invariant(:only_a_deleted_company, "Only a company in the trash is restored")
    invariant(:one_company_per_domain, "Two companies never share a domain")

    invariant(
      :main_contact_is_active_employee,
      "The main contact must be an active person who works at this company"
    )

    invariant(
      :main_contact_revision_is_current,
      "The contact, employment and record lifecycles must still match the reviewed revision"
    )

    invariant(:main_contact_is_present, "Only a selected main contact can be cleared")

    invariant(
      :valid_account_brief,
      "The brief holds up to 2,000 characters of plain text"
    )

    invariant(:valid_account_rating, "Business attractiveness is an integer from 1 to 5")

    invariant(
      :valid_account_tags,
      "Keep at most 20 distinct trimmed nonblank labels of up to 40 characters each"
    )

    invariant(
      :current_account_field_revision,
      "An edit must match the current revision of its own field, independent of the other fields"
    )

    invariant(
      :company_custom_field_available,
      "The field must be active and defined for companies"
    )

    invariant(
      :company_custom_field_version_current,
      "The reviewed definition version must still be current"
    )

    invariant(
      :company_custom_value_revision_current,
      "The field value revision and the record lifecycle revision must both match"
    )

    invariant(
      :company_custom_value_valid,
      "The complete typed value must match the field definition and its limits"
    )

    invariant(
      :company_custom_value_present,
      "Only a present value can be cleared, including zero and false"
    )

    invariant(
      :company_qualification_revision_current,
      "The field and company lifecycle revisions must both match the reviewed revisions"
    )

    invariant(
      :valid_company_employee_count,
      "Employee count is a whole number from 0 to 9223372036854775807"
    )

    invariant(
      :company_industry_tree_current,
      "The reviewed industry directory version must still be current"
    )

    invariant(
      :company_industry_available,
      "Only an active industry in the current directory can be assigned"
    )

    invariant(
      :company_qualification_present,
      "Only a known value can be cleared, including false, zero or an archived industry"
    )

    command :set_company_icp, "Set company ICP",
      by: :member,
      source: "GRO-71 v1",
      description: """
      Direct human members need unrestricted grants for this action, crm.edit_company,
      crm.list_company_qualifications, crm.list_companies and crm.find_company.
      Recheck access on every retry. Return the prior result for the same key and request.
      Refuse changed retries. Check both revisions under the append lock and advance only
      the ICP revision.
      """,
      emits: :company_icp_set,
      rejects: [:only_an_active_company, :company_qualification_revision_current],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:icp, :boolean)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command :clear_company_icp, "Clear company ICP",
      by: :member,
      source: "GRO-71 v1",
      description: """
      Direct human members need unrestricted grants for this action, crm.edit_company,
      crm.list_company_qualifications, crm.list_companies and crm.find_company.
      Recheck access on every retry. Return the prior result for the same key and request.
      Refuse changed retries. Check both revisions under the append lock and advance only
      the ICP revision.
      """,
      emits: :company_icp_cleared,
      rejects: [
        :only_an_active_company,
        :company_qualification_revision_current,
        :company_qualification_present
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_present, :boolean, supplied_by: :host)
    end

    command :set_company_employee_count, "Set company employee count",
      by: :member,
      source: "GRO-71 v1",
      description: """
      Direct human members need unrestricted grants for this action, crm.edit_company,
      crm.list_company_qualifications, crm.list_companies and crm.find_company.
      Recheck access on every retry. Return the prior result for the same key and request.
      Refuse changed retries. Check both revisions under the append lock and advance only
      the employee count revision.
      """,
      emits: :company_employee_count_set,
      rejects: [
        :only_an_active_company,
        :company_qualification_revision_current,
        :valid_company_employee_count
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:employee_count, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command :clear_company_employee_count, "Clear company employee count",
      by: :member,
      source: "GRO-71 v1",
      description: """
      Direct human members need unrestricted grants for this action, crm.edit_company,
      crm.list_company_qualifications, crm.list_companies and crm.find_company.
      Recheck access on every retry. Return the prior result for the same key and request.
      Refuse changed retries. Check both revisions under the append lock and advance only
      the employee count revision.
      """,
      emits: :company_employee_count_cleared,
      rejects: [
        :only_an_active_company,
        :company_qualification_revision_current,
        :company_qualification_present
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_present, :boolean, supplied_by: :host)
    end

    command :set_company_industry, "Set company industry",
      by: :member,
      source: "GRO-71 v1",
      description: """
      Direct human members need unrestricted grants for this action, crm.edit_company,
      crm.list_company_qualifications, crm.list_companies and crm.find_company.
      Require unrestricted crm.get_industry_tree.
      Check the directory version and active node under the same lock.
      Recheck access on every retry. Return the prior result for the same key and request.
      Refuse changed retries. Check both revisions under the append lock and advance only
      the industry revision.
      """,
      emits: :company_industry_set,
      rejects: [
        :only_an_active_company,
        :company_qualification_revision_current,
        :company_industry_tree_current,
        :company_industry_available
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:industry_id, :id)
      field(:expected_tree_version, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:tree_current, :boolean, supplied_by: :host)
      field(:industry_available, :boolean, supplied_by: :host)
    end

    command :clear_company_industry, "Clear company industry",
      by: :member,
      source: "GRO-71 v1",
      description: """
      Direct human members need unrestricted grants for this action, crm.edit_company,
      crm.list_company_qualifications, crm.list_companies and crm.find_company.
      Require unrestricted crm.get_industry_tree. Allow clearing an archived assignment.
      Recheck access on every retry. Return the prior result for the same key and request.
      Refuse changed retries. Check both revisions under the append lock and advance only
      the industry revision.
      """,
      emits: :company_industry_cleared,
      rejects: [
        :only_an_active_company,
        :company_qualification_revision_current,
        :company_qualification_present
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_present, :boolean, supplied_by: :host)
    end

    command :set_company_custom_value, "Set a company custom value",
      by: :member,
      source: "GRO-241 v1",
      description: """
      Human members need this grant, crm.edit_company, unrestricted crm.list_company_custom_values,
      crm.list_companies, crm.find_company and crm.find_custom_field. Recheck on every retry.
      Refuse changed retries. Under the append lock check availability, definition and
      both revisions against edits, archive and lifecycle changes. Derive subject_id
      from company_id. Advance only this value revision. Seal the closed typed JSON envelope.
      """,
      emits: :custom_value_set,
      rejects: [
        :only_an_active_company,
        :company_custom_field_available,
        :company_custom_field_version_current,
        :company_custom_value_revision_current,
        :company_custom_value_valid
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:field_id, {:id, :custom_field})
      field(:expected_field_version, :integer)
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:subject_id, :id, subject: :company_custom_values, supplied_by: :host)
      field(:value_json, :string, personal: :subject_id)
      field(:field_available, :boolean, supplied_by: :host)
      field(:field_version_current, :boolean, supplied_by: :host)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_valid, :boolean, supplied_by: :host)
    end

    command :clear_company_custom_value, "Clear a company custom value",
      by: :member,
      source: "GRO-241 v1",
      description: """
      Human members need this grant, crm.edit_company, unrestricted crm.list_company_custom_values,
      crm.list_companies, crm.find_company and crm.find_custom_field. Recheck on every retry.
      Refuse changed retries. Under the append lock check availability, definition and
      both revisions against edits, archive and lifecycle changes. Derive subject_id
      from company_id. Advance only this value revision. Require a present value.
      """,
      emits: :custom_value_cleared,
      rejects: [
        :only_an_active_company,
        :company_custom_field_available,
        :company_custom_field_version_current,
        :company_custom_value_revision_current,
        :company_custom_value_present
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:field_id, {:id, :custom_field})
      field(:expected_field_version, :integer)
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:subject_id, :id, subject: :company_custom_values, supplied_by: :host)
      field(:field_available, :boolean, supplied_by: :host)
      field(:field_version_current, :boolean, supplied_by: :host)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_present, :boolean, supplied_by: :host)
    end

    command :add_company, "Add a company",
      by: [:member, :mail_sync, :calendar_sync, :workflow],
      creates: true,
      emits: :added,
      rejects: :one_company_per_domain do
      field(:name, :string, optional: true)
      field(:domain_name, :links, optional: true)
      field(:address, :address, optional: true)
      field(:linkedin_link, :links, optional: true)
      field(:annual_revenue, :money, optional: true)
      field(:account_owner_id, {:id, :workspace_member}, optional: true)
      field(:domain_in_use, :boolean, supplied_by: :host)
    end

    command :edit_company, "Change a company's details",
      by: [:member, :workflow],
      emits: :details_changed,
      rejects: [:only_an_active_company, :one_company_per_domain],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:name, :string, optional: true)
      field(:domain_name, :links, optional: true)
      field(:address, :address, optional: true)
      field(:linkedin_link, :links, optional: true)
      field(:annual_revenue, :money, optional: true)
      field(:domain_in_use, :boolean, supplied_by: :host)
    end

    command :assign_account_owner, "Give a company an account owner, or take it away",
      by: :member,
      emits: :account_owner_assigned,
      rejects: :only_an_active_company,
      from: :active,
      or_rejects: :only_an_active_company do
      field(:account_owner_id, {:id, :workspace_member}, optional: true)
    end

    command :select_main_contact, "Select a company's main contact",
      by: :member,
      description: """
      Select or replace the main contact using the revision for this candidate.
      Require permission to select and to list and find both companies and people,
      including on retries. Validate eligibility and revision under the append lock.
      """,
      emits: :main_contact_selected,
      rejects: [
        :only_an_active_company,
        :main_contact_revision_is_current,
        :main_contact_is_active_employee
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:person_id, {:id, :person})
      field(:expected_revision, :string)
      field(:eligible_employee, :boolean, supplied_by: :host)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command :clear_main_contact, "Clear a company's main contact",
      by: :member,
      description: """
      Clear the contact at the reviewed revision. Require permission to clear and to list
      and find both companies and people, including on retries. Check the revision and
      presence of the contact under the append lock.
      """,
      emits: :main_contact_cleared,
      rejects: [
        :only_an_active_company,
        :main_contact_revision_is_current,
        :main_contact_is_present
      ],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :string)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:contact_present, :boolean, supplied_by: :host)
    end

    command :set_account_brief, "Set the account brief",
      by: :member,
      description: """
      Empty text clears the brief.
      Require this command's grant on every attempt. The host checks the brief revision
      under the append lock. Advance only that revision on success.
      """,
      emits: :account_brief_changed,
      rejects: [:only_an_active_company, :current_account_field_revision, :valid_account_brief],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:brief, :string)
      field(:expected_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command :set_account_rating, "Rate the account",
      by: :member,
      description: """
      Rate business attractiveness from 1 to 5.
      Require this command's grant on every attempt. The host checks the rating revision
      under the append lock. Advance only that revision on success.
      """,
      emits: :account_rated,
      rejects: [:only_an_active_company, :current_account_field_revision, :valid_account_rating],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:rating, :integer)
      field(:expected_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command :clear_account_rating, "Clear the account rating",
      by: :member,
      description: """
      An explicit clear advances the rating revision even when no rating is present.
      Require this command's grant on every attempt. The host checks the rating revision
      under the append lock. Advance only that revision on success.
      """,
      emits: :account_rating_cleared,
      rejects: [:only_an_active_company, :current_account_field_revision],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:expected_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command :set_account_tags, "Replace the account tags",
      by: :member,
      description: """
      Trim labels and deduplicate ignoring case, keeping the first spelling and order.
      An empty list clears the tags.
      Require this command's grant on every attempt. The host checks the tags revision
      under the append lock. Advance only that revision on success.
      """,
      emits: :account_tags_changed,
      rejects: [:only_an_active_company, :current_account_field_revision, :valid_account_tags],
      from: :active,
      or_rejects: :only_an_active_company do
      field(:tags, {:list, :string})
      field(:expected_revision, :integer)
      field(:revision_current, :boolean, supplied_by: :host)
    end

    command(:delete_company, "Delete a company to the trash",
      by: [:member, :workflow],
      emits: :deleted,
      rejects: :only_an_active_company,
      from: :active,
      or_rejects: :only_an_active_company
    )

    command(:restore_company, "Restore a company from the trash",
      by: :member,
      emits: :restored,
      rejects: :only_a_deleted_company,
      from: :deleted,
      or_rejects: :only_a_deleted_company
    )

    command :destroy_company, "Destroy a company in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_company, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_company do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :company_icp_set, "Company ICP set", source: "GRO-71 v1" do
      field(:icp, :boolean)
    end

    event(:company_icp_cleared, "Company ICP cleared", source: "GRO-71 v1")

    event :company_employee_count_set, "Company employee count set", source: "GRO-71 v1" do
      field(:employee_count, :integer)
    end

    event(:company_employee_count_cleared, "Company employee count cleared", source: "GRO-71 v1")

    event :company_industry_set, "Company industry set", source: "GRO-71 v1" do
      field(:industry_id, :id)
    end

    event(:company_industry_cleared, "Company industry cleared", source: "GRO-71 v1")

    event :custom_value_set, "Company custom value set", source: "GRO-241 v1" do
      field(:subject_id, :id, subject: :company_custom_values)
      field(:field_id, {:id, :custom_field})
      field(:field_version, :integer)
      field(:revision, :integer)
      field(:lifecycle_revision, :integer)
      field(:value_json, :string, personal: :subject_id)
    end

    event :custom_value_cleared, "Company custom value cleared", source: "GRO-241 v1" do
      field(:subject_id, :id, subject: :company_custom_values)
      field(:field_id, {:id, :custom_field})
      field(:field_version, :integer)
      field(:revision, :integer)
      field(:lifecycle_revision, :integer)
    end

    event :added, "Company added" do
      field(:name, :string, optional: true)
      field(:domain_name, :links, optional: true)
      field(:address, :address, optional: true)
      field(:linkedin_link, :links, optional: true)
      field(:annual_revenue, :money, optional: true)
      field(:account_owner_id, {:id, :workspace_member}, optional: true)
    end

    event :details_changed, "Company details changed" do
      field(:name, :string, optional: true)
      field(:domain_name, :links, optional: true)
      field(:address, :address, optional: true)
      field(:linkedin_link, :links, optional: true)
      field(:annual_revenue, :money, optional: true)
    end

    event :account_owner_assigned, "Account owner assigned" do
      field(:account_owner_id, {:id, :workspace_member}, optional: true)
    end

    event :main_contact_selected, "Main contact selected", source: "GRO-73 v1" do
      field(:person_id, {:id, :person})
    end

    event(:main_contact_cleared, "Main contact cleared", source: "GRO-73 v1")

    event :account_brief_changed, "Account brief changed", source: "GRO-75 v2" do
      field(:subject_id, :id, subject: :company_account_context)
      field(:brief, :string, personal: :subject_id)
    end

    event :account_rated, "Account rated", source: "GRO-75 v2" do
      field(:rating, :integer)
    end

    event(:account_rating_cleared, "Account rating cleared", source: "GRO-75 v2")

    event :account_tags_changed, "Account tags changed", source: "GRO-75 v2" do
      field(:subject_id, :id, subject: :company_account_context)
      field(:tags, {:list, :string}, personal: :subject_id)
    end

    event(:deleted, "Company deleted to the trash")
    event(:restored, "Company restored from the trash")
    event(:destroyed, "Company destroyed for good")
  end

  read_model :companies, "Companies",
    projects: [:added, :details_changed, :account_owner_assigned, :deleted, :restored, :destroyed] do
    field(:company_id, {:id, :company})
    field(:name, :string, optional: true)
    field(:domain_name, :links, optional: true)
    field(:address, :address, optional: true)
    field(:linkedin_link, :links, optional: true)
    field(:annual_revenue, :money, optional: true)
    field(:account_owner_id, {:id, :workspace_member}, optional: true)
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  # Search reads the existing directory rows. Its separate result shape limits what the API sends.
  read_model :company_search_hits, "Company search results", projects: [] do
    field(:kind, {:enum, [:company]})
    field(:id, :id)
    field(:label, :string)
  end

  query :search_companies, "Search companies by name",
    reads: :company_search_hits,
    by: :member,
    description: """
    Each page requires permission to search and list companies and read each matching company.
    Return up to 20 active records with nonblank display names. Match literal text ignoring
    case, ranking exact matches before prefixes and other substrings, then by normalized
    name and ID. Blank terms, terms over 128 UTF-8 bytes before or after trimming, and
    pages outside 1–100 return no results.
    """ do
    param(:term, :string, label: "Text in the display name")

    param(:page, :integer,
      optional: true,
      label: "Page number, starting at 1 and defaulting to 1"
    )
  end

  read_model :company_directory_rows, "Company directory rows", projects: [] do
    field(:company_id, {:id, :company})
    field(:name, :string, optional: true)
    field(:domain_name, :links, optional: true)
    field(:annual_revenue, :money, optional: true)
    field(:account_owner_id, {:id, :workspace_member}, optional: true)
    field(:added_at, :timestamp)
  end

  query :page_companies, "Page and sort companies",
    reads: :company_directory_rows,
    by: :member,
    description: """
    Recheck permission to page, list and find companies on every request. Refuse missing
    grants or unsupported scopes. Check field and source access before filtering, sorting
    or returning fields. Invalid bounds or any invalid or unauthorized filter branch yield
    no rows without reading records. Apply access, trash, search and filters in SQL before
    paging. Sort domains by primary URL. Put nulls last in both directions and break ties
    by company ID ascending.
    """ do
    param(:page, :integer, optional: true, label: "Page number from 1 to 1,000, default 1")
    param(:page_size, :integer, optional: true, label: "Rows per page from 1 to 100, default 25")

    param(:sort, {:enum, [:name, :domain, :owner, :added]},
      optional: true,
      label: "Sort field, default name"
    )

    param(:dir, {:enum, [:asc, :desc]}, optional: true, label: "Direction, default ascending")
    param(:in_trash, :boolean, optional: true, label: "Trash only when true, default false")

    param(:filter, :string,
      optional: true,
      label:
        "Directory JSON up to 4,096 UTF-8 bytes before decoding. Compare revenue within one currency."
    )

    param(:q, :string,
      optional: true,
      label: "Literal case-insensitive company name search up to 128 UTF-8 bytes"
    )
  end

  read_model :company_directory_summary, "Company coverage and annual revenue", projects: [] do
    field(:dimension, {:enum, [:footer, :owner, :icp, :industry_id]},
      label: "One footer even for zero matches, then observed groups in stable key order"
    )

    field(:account_owner_id, {:id, :workspace_member},
      optional: true,
      label: "Owner group only, absent for unassigned"
    )

    field(:icp, :boolean, optional: true, label: "ICP group only, false differs from unknown")

    field(:industry_id, :id,
      optional: true,
      label: "Direct industry group only, absent for unassigned"
    )

    field(:company_count, :integer, label: "Distinct matching companies before pagination")
    field(:known_revenue_count, :integer, label: "Companies with revenue, including zero")
    field(:unknown_revenue_count, :integer, label: "Companies missing revenue")

    field(:revenue_by_currency, {:list, :money},
      label: "Known annual revenue subtotals, one per original currency"
    )

    field(:overflow_currencies, {:list, :currency_code},
      label: "Currencies withheld because the sum overflowed"
    )
  end

  query :company_directory_totals, "Count companies and sum annual revenue by currency",
    reads: :company_directory_summary,
    by: :member,
    source: "GRO-81 v1",
    description: """
    Require direct unrestricted grants for this read, page_companies, list_companies
    and find_company independently of ABV. No delegation, automation or admin bypass.
    Recheck view, column and source access each time. Hide affected counts and sums
    on access or integrity failure. Reject duplicate inputs. Use one snapshot of all
    authorized page_companies matches before paging. Count each company once per
    footer and selected group. Restart at page one on material change.
    """ do
    param(:q, :string,
      optional: true,
      label: "Literal case-insensitive company name search up to 128 UTF-8 bytes"
    )

    param(:filter, :string,
      optional: true,
      label:
        "Directory JSON up to 4,096 UTF-8 bytes. Any invalid or unauthorized branch, even under OR, yields no summary. Active parents include archived descendants once. Pause direct archived filters."
    )

    param(:in_trash, :boolean, optional: true, label: "Trash only when true, default false")

    param(:group_by, {:enum, [:owner, :icp, :industry_id]},
      optional: true,
      label:
        "Omit for footer only. Require list_company_qualifications and complete data for ICP or industry. Industry also requires get_industry_tree and the current tree."
    )
  end

  query :list_companies, "Companies, by name", reads: :companies, by: [:member, :workflow] do
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  read_model :company_metric_explanation, "Evidence for an active company formula",
    projects: [] do
    field(:company_id, {:id, :company})
    field(:metric_id, {:id, :metric})
    field(:metric_version, :integer)
    field(:metric_revision, :integer)
    field(:effective_date, :date)
    field(:as_of, :timestamp)
    field(:state, {:enum, [:known, :unknown, :calculation_error]})
    field(:expression_version, :integer)
    field(:evaluator_version, :integer)
    field(:unit, :string)

    field(:value, :string,
      optional: true,
      label: "Exact decimal text or integer millionths for money"
    )

    field(:inputs_json, :string,
      label: "Typed inputs with units, states, source versions, revisions and effective dates"
    )

    field(:steps_json, :string,
      label: "Evaluated operations in order without formula packages or test cases"
    )

    field(:reference, :string)
    field(:expires_at, :timestamp)
  end

  query :explain_company_metric, "Explain an active company formula",
    reads: :company_metric_explanation,
    by: :member,
    returns: :one,
    source: "GRO-245 v1",
    description: """
    Require direct unrestricted human grants for this read, list and find for
    metrics and companies, find_custom_field and list_company_custom_values
    for every referenced field. Replay also requires company_custom_value_history.
    Use an enabled effective same-record formula. Table requires a current
    shared Companies view and matching column. Recheck both on linked preview.
    """ do
    param(:company_id, {:id, :company})
    param(:metric_id, {:id, :metric})
    param(:surface, {:enum, [:detail, :table]})
    param(:view_id, {:id, :workspace_directory_view}, optional: true)
    param(:reference, :string, optional: true)
  end

  query :find_company, "A company", reads: :companies, by: [:member, :workflow], returns: :one do
    param(:company_id, {:id, :company})
  end

  read_model :company_main_contacts, "Company main contacts",
    delivery: :in_transaction,
    projects: [
      :added,
      :deleted,
      :restored,
      :destroyed,
      :main_contact_selected,
      :main_contact_cleared,
      :person_added,
      :person_company_changed,
      :person_deleted,
      :person_restored,
      :person_destroyed
    ] do
    field(:company_id, {:id, :company})
    field(:person_id, {:id, :person}, optional: true)
    field(:revision, :string)
  end

  query :find_company_main_contact, "A company's main contact",
    reads: :company_main_contacts,
    by: :member,
    returns: :one,
    description: """
    Require permission for this query and to list and find both companies and people.
    Return the active company's current selection and an opaque revision covering selection,
    employment and lifecycle changes, including the candidate when supplied. Moving away,
    unlinking, trashing or destroying either linked record invalidates the selection.
    Restoration never selects a contact.
    """ do
    param(:company_id, {:id, :company})
    param(:candidate_id, {:id, :person}, optional: true, label: "Person considered for selection")
  end

  read_model :account_contexts, "Account context",
    delivery: :in_transaction,
    projects: [
      :added,
      :account_brief_changed,
      :account_rated,
      :account_rating_cleared,
      :account_tags_changed,
      :deleted,
      :restored,
      :destroyed
    ] do
    field(:company_id, :id, subject: :company_account_context)
    field(:brief, :string, personal: :company_id)
    field(:brief_revision, :integer)
    field(:rating, :integer, optional: true)
    field(:rating_revision, :integer)
    field(:tags, {:list, :string}, personal: :company_id)
    field(:tags_revision, :integer)
  end

  query :find_account_context, "A company's account context",
    reads: :account_contexts,
    by: :member,
    returns: :one,
    description: """
    Require both crm.find_account_context and crm.find_company for this company on every read.
    Start empty and unrated with zero revisions, including on replay.
    Trash hides the context. Restore retains it. Destruction removes it.
    Seal the brief and the entire tag list in storage under the company's account context key.
    On replay, skip erased content without resealing it or creating a new key.
    Keep values out of logs, workflow inputs, search, dashboard dimensions and the timeline.
    """ do
    param(:company_id, {:id, :company})
  end

  effect(:erase_destroyed_account_context, "Erase the destroyed company's account context key",
    handles: :destroyed,
    delivery: :at_least_once,
    idempotency: [key: :event_id, owner: :self],
    source: "GRO-75 v2"
  )

  read_model :company_qualifications, "Company qualifications",
    delivery: :in_transaction,
    projects: [
      :added,
      :deleted,
      :restored,
      :destroyed,
      :company_icp_set,
      :company_icp_cleared,
      :company_employee_count_set,
      :company_employee_count_cleared,
      :company_industry_set,
      :company_industry_cleared
    ] do
    field(:company_id, :id)
    field(:icp, :boolean, optional: true)
    field(:employee_count, :integer, optional: true)
    field(:industry_id, :id, optional: true)
    field(:icp_revision, :integer)
    field(:employee_count_revision, :integer)
    field(:industry_revision, :integer, optional: true)
    field(:lifecycle_revision, :integer)
  end

  query :list_company_qualifications, "Read company qualifications",
    reads: :company_qualifications,
    by: :member,
    source: "GRO-71 v1",
    description: """
    Direct human members need unrestricted crm.list_company_qualifications, crm.list_companies
    and crm.find_company. Without unrestricted crm.get_industry_tree, hide industry ID and
    revision together. Return accessible companies in input order for the selected state.
    Invalid lists return no rows. Preserve false and zero separately from unknown values.
    Pause direct archived industry filters until restored or repaired. Active parents include
    archived descendants.
    """ do
    param(:record_ids, :string, label: "One to 100 distinct comma-separated company IDs")
    param(:in_trash, :boolean, optional: true, label: "Trash only when true, default false")
  end

  read_model :company_custom_values, "Company custom value state",
    delivery: :in_transaction,
    projects: [:added, :deleted, :restored, :destroyed, :custom_value_set, :custom_value_cleared] do
    field(:company_id, :id, subject: :company_custom_values)
    field(:field_id, {:id, :custom_field})
    field(:field_version, :integer)
    field(:revision, :integer)
    field(:lifecycle_revision, :integer)
    field(:status, {:enum, [:never_entered, :set, :cleared]})
    field(:value_json, :string, optional: true, personal: :company_id)
    field(:value_field_version, :integer, optional: true)
  end

  query :list_company_custom_values, "Read current company custom values",
    reads: :company_custom_values,
    by: :member,
    source: "GRO-241 v1",
    description: """
    Human members need unrestricted crm.list_companies, crm.find_company and crm.find_custom_field
    and crm.list_company_custom_values on every read. Read one active field of this kind.
    Reject batches outside 1 to 100 unique IDs. Return current field_version and the
    last change's value_field_version separately. Start never entered at revision zero.
    A clear has its own revision and no value. Zero and false remain set. Omit unavailable
    records.
    """ do
    param(:record_ids, :string, label: "One to 100 distinct comma-separated record IDs")
    param(:field_id, {:id, :custom_field})
  end

  read_model :company_custom_value_changes, "Company custom value history",
    delivery: :in_transaction,
    projects: [:added, :deleted, :restored, :destroyed, :custom_value_set, :custom_value_cleared] do
    field(:company_id, :id, subject: :company_custom_values)
    field(:field_id, {:id, :custom_field})
    field(:field_version, :integer)
    field(:revision, :integer)
    field(:lifecycle_revision, :integer)
    field(:status, {:enum, [:set, :cleared]})
    field(:value_json, :string, optional: true, personal: :company_id)
  end

  query :company_custom_value_history, "Read historical company custom values",
    reads: :company_custom_value_changes,
    by: :member,
    source: "GRO-241 v1",
    description: """
    Human members need unrestricted crm.list_companies, crm.find_company and crm.find_custom_field
    and crm.list_company_custom_values on every read. Also require this history grant.
    Include archived fields and link revisions to their original definition versions.
    Read newest first, strictly below the cursor after page one. Retain sealed history
    through replacement, clear and archive until record erasure. Values alone never block archive.
    """ do
    param(:company_id, {:id, :company})
    param(:field_id, {:id, :custom_field})
    param(:cursor, :string, label: "start or the last returned revision")
    param(:limit, :integer, label: "Page size from 1 to 100")
  end

  effect(:erase_destroyed_company_custom_values, "Erase the destroyed company's custom value key",
    handles: :destroyed,
    delivery: :at_least_once,
    idempotency: [key: :event_id, owner: :self],
    source: "GRO-241 v1"
  )

  process_manager :empty_trash, "A company's time in the trash" do
    correlate(:company_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)
    timer(:purge, "The end of its time in the trash", wait: {30, :day}, issues: :destroy_company)
    ends_on(:destroyed)
  end

  scenario "a member records that a company does not fit the ideal customer profile" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_icp, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      icp: false,
      revision_current: true
    })

    expect(:company_icp_set, %{icp: false})
  end

  scenario "a form from before trash and restoration cannot change ICP" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:deleted)
    given(:restored)

    command(:set_company_icp, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      icp: false,
      revision_current: false
    })

    rejected(:company_qualification_revision_current)
  end

  scenario "a member clears an explicit negative ICP assessment" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:company_icp_set, %{icp: false})

    command(:clear_company_icp, %{
      expected_revision: 1,
      expected_lifecycle_revision: 0,
      revision_current: true,
      value_present: true
    })

    expect(:company_icp_cleared)
  end

  scenario "an unknown ICP assessment cannot be cleared" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:clear_company_icp, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      revision_current: true,
      value_present: false
    })

    rejected(:company_qualification_present)
  end

  scenario "a member records zero employees" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_employee_count, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      employee_count: 0,
      revision_current: true
    })

    expect(:company_employee_count_set, %{employee_count: 0})
  end

  scenario "a negative employee count is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_employee_count, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      employee_count: -1,
      revision_current: true
    })

    rejected(:valid_company_employee_count)
  end

  scenario "a member clears a known count of zero employees" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:company_employee_count_set, %{employee_count: 0})

    command(:clear_company_employee_count, %{
      expected_revision: 1,
      expected_lifecycle_revision: 0,
      revision_current: true,
      value_present: true
    })

    expect(:company_employee_count_cleared)
  end

  scenario "a member selects an active industry in the reviewed tree" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_industry, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      industry_id: "industry-1",
      expected_tree_version: 1,
      revision_current: true,
      tree_current: true,
      industry_available: true
    })

    expect(:company_industry_set, %{industry_id: "industry-1"})
  end

  scenario "a changed industry tree requires a fresh selection" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_industry, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      industry_id: "industry-1",
      expected_tree_version: 1,
      revision_current: true,
      tree_current: false,
      industry_available: true
    })

    rejected(:company_industry_tree_current)
  end

  scenario "an archived industry cannot be selected in the current tree" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_industry, %{
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      industry_id: "industry-1",
      expected_tree_version: 2,
      revision_current: true,
      tree_current: true,
      industry_available: false
    })

    rejected(:company_industry_available)
  end

  scenario "a member clears a retained industry by company revision" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:company_industry_set, %{industry_id: "industry-1"})

    command(:clear_company_industry, %{
      expected_revision: 1,
      expected_lifecycle_revision: 0,
      revision_current: true,
      value_present: true
    })

    expect(:company_industry_cleared)
  end

  scenario "a member sets zero on the company at revision one" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      value_json: ~s|{"type":"number","value":0}|,
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_valid: true
    })

    expect(:custom_value_set, %{
      subject_id: "company-1",
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      field_version: 1,
      revision: 1,
      lifecycle_revision: 0,
      value_json: ~s|{"type":"number","value":0}|
    })
  end

  scenario "a member clears the company value after entering zero" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    given(:custom_value_set, %{
      subject_id: "company-1",
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      field_version: 1,
      revision: 1,
      lifecycle_revision: 0,
      value_json: ~s|{"type":"number","value":0}|
    })

    command(:clear_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 1,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_present: true
    })

    expect(:custom_value_cleared, %{
      subject_id: "company-1",
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      field_version: 1,
      revision: 2,
      lifecycle_revision: 0
    })
  end

  scenario "an archived field refuses a company value" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      value_json: ~s|{"type":"number","value":0}|,
      field_available: false,
      field_version_current: true,
      revision_current: true,
      value_valid: true
    })

    rejected(:company_custom_field_available)
  end

  scenario "a changed field definition invalidates the company edit" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      value_json: ~s|{"type":"number","value":0}|,
      field_available: true,
      field_version_current: false,
      revision_current: true,
      value_valid: true
    })

    rejected(:company_custom_field_version_current)
  end

  scenario "restoring the company invalidates an open value edit" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:deleted)
    given(:restored)

    command(:set_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      value_json: ~s|{"type":"number","value":0}|,
      field_available: true,
      field_version_current: true,
      revision_current: false,
      value_valid: true
    })

    rejected(:company_custom_value_revision_current)
  end

  scenario "a null value fails the company field rules" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      value_json: ~s|{"type":"number","value":null}|,
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_valid: false
    })

    rejected(:company_custom_value_valid)
  end

  scenario "a never entered company value cannot be cleared" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:clear_company_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "company-1",
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_present: false
    })

    rejected(:company_custom_value_present)
  end

  scenario "a member adds a company" do
    command(:add_company, %{
      name: "Airbnb",
      domain_name: %{primary_link_url: "https://airbnb.com"},
      domain_in_use: false
    })

    expect(:added, %{name: "Airbnb", domain_name: %{primary_link_url: "https://airbnb.com"}})
  end

  scenario "a company is not added with a domain another company has" do
    command(:add_company, %{
      name: "Airbnb",
      domain_name: %{primary_link_url: "https://airbnb.com"},
      domain_in_use: true
    })

    rejected(:one_company_per_domain)
  end

  scenario "a member changes a company's details" do
    given(:added, %{name: "Airbnb"})

    command(:edit_company, %{
      name: "Airbnb, Inc.",
      annual_revenue: %{amount_micros: 1_000_000_000_000, currency_code: "USD"},
      domain_in_use: false
    })

    expect(:details_changed, %{name: "Airbnb, Inc."})
  end

  scenario "a company in the trash is not changed" do
    given(:added, %{name: "Airbnb"})
    given(:deleted)
    command(:edit_company, %{name: "Airbnb, Inc.", domain_in_use: false})
    rejected(:only_an_active_company)
  end

  scenario "a member gives a company an account owner" do
    given(:added, %{name: "Airbnb"})
    command(:assign_account_owner, %{account_owner_id: "member-tim"})
    expect(:account_owner_assigned, %{account_owner_id: "member-tim"})
  end

  scenario "a member selects an active employee as the main contact" do
    actor(:member)
    given(:added, %{name: "Airbnb"})

    command(:select_main_contact, %{
      person_id: "person-1",
      expected_revision: "current",
      eligible_employee: true,
      revision_current: true
    })

    expect(:main_contact_selected, %{person_id: "person-1"})
  end

  scenario "a member cannot select someone who works at another company" do
    actor(:member)
    given(:added, %{name: "Airbnb"})

    command(:select_main_contact, %{
      person_id: "person-2",
      expected_revision: "current",
      eligible_employee: false,
      revision_current: true
    })

    rejected(:main_contact_is_active_employee)
  end

  scenario "a stale selection cannot replace a newer main contact" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    given(:main_contact_selected, %{person_id: "person-1"})

    command(:select_main_contact, %{
      person_id: "person-2",
      expected_revision: "earlier",
      eligible_employee: true,
      revision_current: false
    })

    rejected(:main_contact_revision_is_current)
  end

  scenario "a member clears the selected main contact" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    given(:main_contact_selected, %{person_id: "person-1"})

    command(:clear_main_contact, %{
      expected_revision: "current",
      revision_current: true,
      contact_present: true
    })

    expect(:main_contact_cleared)
  end

  scenario "a member cannot clear an absent main contact" do
    actor(:member)
    given(:added, %{name: "Airbnb"})

    command(:clear_main_contact, %{
      expected_revision: "current",
      revision_current: true,
      contact_present: false
    })

    rejected(:main_contact_is_present)
  end

  scenario "a stale clear cannot remove a newer main contact" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    given(:main_contact_selected, %{person_id: "person-1"})
    given(:main_contact_selected, %{person_id: "person-2"})

    command(:clear_main_contact, %{
      expected_revision: "earlier",
      revision_current: false,
      contact_present: true
    })

    rejected(:main_contact_revision_is_current)
  end

  scenario "a member finds the selected main contact" do
    given(:added, %{company_id: "company-1", name: "Airbnb"})

    given(:person_added, %{
      person_id: "person-1",
      subject_id: "person-1",
      company_id: "company-1"
    })

    given(:main_contact_selected, %{company_id: "company-1", person_id: "person-1"})
    query(:find_company_main_contact, %{company_id: "company-1"})
    answers(%{company_id: "company-1", person_id: "person-1"})
  end

  scenario "a member edits the brief after independent rating and tag changes" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{rating: 5})
    given(:account_tags_changed, %{subject_id: "company-1", tags: ["Retail"]})

    command(:set_account_brief, %{
      brief: "Renew in May",
      expected_revision: 0,
      revision_current: true
    })

    expect(:account_brief_changed, %{subject_id: "company-1", brief: "Renew in May"})
  end

  scenario "a member rates the account" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    command(:set_account_rating, %{rating: 5, expected_revision: 0, revision_current: true})
    expect(:account_rated, %{rating: 5})
  end

  scenario "a member clears the rating at its own revision" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{rating: 5})
    given(:account_brief_changed, %{subject_id: "company-1", brief: "Renew in May"})
    command(:clear_account_rating, %{expected_revision: 1, revision_current: true})
    expect(:account_rating_cleared)
  end

  scenario "a member trims tags and keeps first spelling and order ignoring case" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_tags, %{
      tags: [" Retail ", "Pilot", "retail", " PILOT "],
      expected_revision: 0,
      revision_current: true
    })

    expect(:account_tags_changed, %{subject_id: "company-1", tags: ["Retail", "Pilot"]})
  end

  scenario "empty text clears the brief" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_brief_changed, %{subject_id: "company-1", brief: "Renew in May"})
    command(:set_account_brief, %{brief: "", expected_revision: 1, revision_current: true})
    expect(:account_brief_changed, %{subject_id: "company-1", brief: ""})
  end

  scenario "an empty list clears the tags" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_tags_changed, %{subject_id: "company-1", tags: ["Retail"]})
    command(:set_account_tags, %{tags: [], expected_revision: 1, revision_current: true})
    expect(:account_tags_changed, %{subject_id: "company-1", tags: []})
  end

  scenario "a brief over 2000 characters is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_brief, %{
      brief:
        "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
      expected_revision: 0,
      revision_current: true
    })

    rejected(:valid_account_brief)
  end

  scenario "a rating above five is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    command(:set_account_rating, %{rating: 6, expected_revision: 0, revision_current: true})
    rejected(:valid_account_rating)
  end

  scenario "zero cannot stand for an absent rating" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    command(:set_account_rating, %{rating: 0, expected_revision: 0, revision_current: true})
    rejected(:valid_account_rating)
  end

  scenario "a tag cannot be blank after trimming" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_tags, %{
      tags: ["Retail", "  "],
      expected_revision: 0,
      revision_current: true
    })

    rejected(:valid_account_tags)
  end

  scenario "a trimmed label over forty characters is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_tags, %{
      tags: ["xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"],
      expected_revision: 0,
      revision_current: true
    })

    rejected(:valid_account_tags)
  end

  scenario "more than twenty distinct tags are refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_tags, %{
      tags: [
        "T0",
        "T1",
        "T2",
        "T3",
        "T4",
        "T5",
        "T6",
        "T7",
        "T8",
        "T9",
        "T10",
        "T11",
        "T12",
        "T13",
        "T14",
        "T15",
        "T16",
        "T17",
        "T18",
        "T19",
        "T20"
      ],
      expected_revision: 0,
      revision_current: true
    })

    rejected(:valid_account_tags)
  end

  scenario "a stale brief edit is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_brief_changed, %{subject_id: "company-1", brief: "Renew in May"})
    command(:set_account_brief, %{brief: "Old", expected_revision: 0, revision_current: false})
    rejected(:current_account_field_revision)
  end

  scenario "trash prevents a brief edit" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_brief_changed, %{subject_id: "company-1", brief: "Renew in May"})
    given(:deleted)
    command(:set_account_brief, %{brief: "Old", expected_revision: 1, revision_current: true})
    rejected(:only_an_active_company)
  end

  scenario "a stale rating edit is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{rating: 5})
    command(:set_account_rating, %{rating: 1, expected_revision: 0, revision_current: false})
    rejected(:current_account_field_revision)
  end

  scenario "trash prevents a rating edit" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{rating: 5})
    given(:deleted)
    command(:set_account_rating, %{rating: 1, expected_revision: 1, revision_current: true})
    rejected(:only_an_active_company)
  end

  scenario "a stale rating clear edit is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{rating: 5})
    command(:clear_account_rating, %{expected_revision: 0, revision_current: false})
    rejected(:current_account_field_revision)
  end

  scenario "trash prevents a rating clear edit" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{rating: 5})
    given(:deleted)
    command(:clear_account_rating, %{expected_revision: 1, revision_current: true})
    rejected(:only_an_active_company)
  end

  scenario "a stale tags edit is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_tags_changed, %{subject_id: "company-1", tags: ["Retail"]})
    command(:set_account_tags, %{tags: ["Old"], expected_revision: 0, revision_current: false})
    rejected(:current_account_field_revision)
  end

  scenario "trash prevents a tags edit" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_tags_changed, %{subject_id: "company-1", tags: ["Retail"]})
    given(:deleted)
    command(:set_account_tags, %{tags: ["Old"], expected_revision: 1, revision_current: true})
    rejected(:only_an_active_company)
  end

  scenario "clearing an absent rating records an explicit clear" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    command(:clear_account_rating, %{expected_revision: 0, revision_current: true})
    expect(:account_rating_cleared)
  end

  scenario "a member rates the account at the minimum of one" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    command(:set_account_rating, %{rating: 1, expected_revision: 0, revision_current: true})
    expect(:account_rated, %{rating: 1})
  end

  scenario "a brief of exactly 2000 characters is accepted" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_brief, %{
      brief:
        "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
      expected_revision: 0,
      revision_current: true
    })

    expect(:account_brief_changed, %{
      subject_id: "company-1",
      brief:
        "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
    })
  end

  scenario "twenty distinct tags including a forty character label fit after trimming and deduplication" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})

    command(:set_account_tags, %{
      tags: [
        " xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx ",
        "T0",
        "T1",
        "T2",
        "T3",
        "T4",
        "T5",
        "T6",
        "T7",
        "T8",
        "T9",
        "T10",
        "T11",
        "T12",
        "T13",
        "T14",
        "T15",
        "T16",
        "T17",
        "T18",
        " t0 "
      ],
      expected_revision: 0,
      revision_current: true
    })

    expect(:account_tags_changed, %{
      subject_id: "company-1",
      tags: [
        "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
        "T0",
        "T1",
        "T2",
        "T3",
        "T4",
        "T5",
        "T6",
        "T7",
        "T8",
        "T9",
        "T10",
        "T11",
        "T12",
        "T13",
        "T14",
        "T15",
        "T16",
        "T17",
        "T18"
      ]
    })
  end

  scenario "a repeated clear at the old rating revision is refused" do
    actor(:member)
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rating_cleared)
    command(:clear_account_rating, %{expected_revision: 0, revision_current: false})
    rejected(:current_account_field_revision)
  end

  scenario "an existing company starts without an invented rating" do
    given(:added, %{company_id: "company-1", name: "Example"})
    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "",
      brief_revision: 0,
      rating: nil,
      rating_revision: 0,
      tags: [],
      tags_revision: 0
    })
  end

  scenario "changing the brief preserves rating and tags" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "Renew in May",
      brief_revision: 1,
      rating: 5,
      rating_revision: 1,
      tags: ["Retail"],
      tags_revision: 1
    })
  end

  scenario "clearing the rating advances only its revision" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    given(:account_rating_cleared, %{company_id: "company-1"})
    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "Renew in May",
      brief_revision: 1,
      rating: nil,
      rating_revision: 2,
      tags: ["Retail"],
      tags_revision: 1
    })
  end

  scenario "clearing brief and tags preserves the rating" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    given(:account_brief_changed, %{company_id: "company-1", subject_id: "company-1", brief: ""})
    given(:account_tags_changed, %{company_id: "company-1", subject_id: "company-1", tags: []})
    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "",
      brief_revision: 2,
      rating: 5,
      rating_revision: 1,
      tags: [],
      tags_revision: 2
    })
  end

  scenario "trash hides account context" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    given(:deleted, %{company_id: "company-1"})
    query(:find_account_context, %{company_id: "company-1"})
    answers(nil)
  end

  scenario "restoring a company preserves account context and revisions" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    given(:deleted, %{company_id: "company-1"})
    given(:restored, %{company_id: "company-1"})
    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "Renew in May",
      brief_revision: 1,
      rating: 5,
      rating_revision: 1,
      tags: ["Retail"],
      tags_revision: 1
    })
  end

  scenario "a destroyed company has no account context" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    given(:deleted, %{company_id: "company-1"})
    given(:destroyed, %{company_id: "company-1"})
    query(:find_account_context, %{company_id: "company-1"})
    answers(nil)
  end

  scenario "an explicit clear when unrated advances only the rating revision" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rating_cleared, %{company_id: "company-1"})
    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "",
      brief_revision: 0,
      rating: nil,
      rating_revision: 1,
      tags: [],
      tags_revision: 0
    })
  end

  scenario "an account restored after clearing retains empty values and their revisions" do
    given(:added, %{company_id: "company-1", name: "Example"})
    given(:account_rated, %{company_id: "company-1", rating: 5})

    given(:account_tags_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      tags: ["Retail"]
    })

    given(:account_brief_changed, %{
      company_id: "company-1",
      subject_id: "company-1",
      brief: "Renew in May"
    })

    given(:account_brief_changed, %{company_id: "company-1", subject_id: "company-1", brief: ""})
    given(:account_tags_changed, %{company_id: "company-1", subject_id: "company-1", tags: []})
    given(:account_rating_cleared, %{company_id: "company-1"})
    given(:deleted, %{company_id: "company-1"})
    given(:restored, %{company_id: "company-1"})
    query(:find_account_context, %{company_id: "company-1"})

    answers(%{
      company_id: "company-1",
      brief: "",
      brief_revision: 2,
      rating: nil,
      rating_revision: 2,
      tags: [],
      tags_revision: 2
    })
  end

  scenario "a member deletes a company to the trash" do
    given(:added, %{name: "Airbnb"})
    command(:delete_company)
    expect(:deleted)
  end

  scenario "a member restores a company from the trash" do
    given(:added, %{name: "Airbnb"})
    given(:deleted)
    command(:restore_company)
    expect(:restored)
  end

  scenario "an active company is not restored" do
    given(:added, %{name: "Airbnb"})
    command(:restore_company)
    rejected(:only_a_deleted_company)
  end

  scenario "the active companies, by name" do
    given(:added, %{company_id: "company-b", name: "Brex"})
    given(:added, %{company_id: "company-a", name: "Airbnb"})
    given(:added, %{company_id: "company-c", name: "Cruise"})
    given(:deleted, %{company_id: "company-c"})
    query(:list_companies)
    answers([%{name: "Airbnb"}, %{name: "Brex"}])
  end

  scenario "one company" do
    given(:added, %{company_id: "company-a", name: "Airbnb"})
    query(:find_company, %{company_id: "company-a"})
    answers(%{name: "Airbnb"})
  end

  scenario "a member destroys a company in the trash for good" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    given(:deleted)
    command(:destroy_company)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy a company deleted again" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_company)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy a company deleted again" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_company, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "a company not in the trash is not destroyed" do
    actor(:member)
    given(:added, %{name: "Airbnb"})
    command(:destroy_company)
    rejected(:only_a_deleted_company)
  end

  scenario "a company deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{company_id: "company-1"})
    sets(:purge)
  end

  scenario "a company restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{company_id: "company-1"})
    on(:restored, %{company_id: "company-1"})
    cancels(:purge)
  end

  scenario "a company deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{company_id: "company-1"})
    given(:restored, %{company_id: "company-1"})
    on(:deleted, %{company_id: "company-1"})
    sets(:purge)
  end

  scenario "a company left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{company_id: "company-1"})
    on(:purge)
    issues(:destroy_company, %{company_id: "company-1"})
  end

  scenario "a company destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{company_id: "company-1"})
    on(:destroyed, %{company_id: "company-1"})
    ended(true)
  end

  scenario "a company destroyed for good leaves the trash" do
    given(:added, %{company_id: "company-a", name: "Airbnb"})
    given(:deleted, %{company_id: "company-a"})
    given(:destroyed, %{company_id: "company-a"})
    query(:list_companies, %{in_trash: true})
    answers([])
  end

  scenario "the calendar import adds the company of a work domain it met" do
    actor(:calendar_sync)

    command(:add_company, %{
      name: "Airbnb",
      domain_name: %{primary_link_url: "https://airbnb.com"},
      domain_in_use: false
    })

    expect(:added, %{name: "Airbnb"})
  end

  scenario "a workflow's step: add company" do
    actor(:workflow)
    command(:add_company, %{name: "Airbnb", domain_in_use: false})
    expect(:added)
  end

  scenario "a workflow's step: edit company" do
    actor(:workflow)
    given(:added, %{name: "Airbnb"})
    command(:edit_company, %{name: "Airbnb, Inc.", domain_in_use: false})
    expect(:details_changed)
  end

  scenario "a workflow's step: delete company" do
    actor(:workflow)
    given(:added, %{name: "Airbnb"})
    command(:delete_company)
    expect(:deleted)
  end
end

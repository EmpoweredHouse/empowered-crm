defmodule Crm.Contracts.Companies do
  @moduledoc """
  The companies the business has or wants a relationship with: Twenty's Company. A member adds
  one, changes its details, gives it an account owner, and deletes it to the trash, from where it
  is restored. Two companies never share a domain.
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

  query :list_companies, "Companies, by name", reads: :companies, by: [:member, :workflow] do
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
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

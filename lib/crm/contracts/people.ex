defmodule Crm.Contracts.People do
  @moduledoc """
  The people the business knows: Twenty's Person. A member adds one, changes their details, moves
  them to a company or out of one, and deletes them to the trash, from where they are restored.
  Two people never share a primary email.

  A person's details are their personal data: every event seals them with the person's key,
  under `subject_id`, which is always the person's own id, so erasing the person
  (`EhosContract.erase(:person, person_id, …)`) leaves the log saying what happened and no longer
  to whom.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.people"

  consumes(Crm.Contracts.Companies, [:destroyed], as: [destroyed: :company_destroyed])

  aggregate :person, "Person" do
    identity(:person_id, generated: :uuid)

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

    invariant(:only_an_active_person, "A person in the trash is not changed")
    invariant(:only_a_deleted_person, "Only a person in the trash is restored")
    invariant(:one_person_per_email, "Two people never share a primary email")

    invariant(:only_an_unowned_person, "Only a person without an owner can be claimed")
    invariant(:only_the_person_owner, "Only the current owner can release a person")

    invariant(:person_custom_field_available, "The field must be active and defined for people")

    invariant(
      :person_custom_field_version_current,
      "The reviewed definition version must still be current"
    )

    invariant(
      :person_custom_value_revision_current,
      "The field value revision and the record lifecycle revision must both match"
    )

    invariant(
      :person_custom_value_valid,
      "The complete typed value must match the field definition and its limits"
    )

    invariant(
      :person_custom_value_present,
      "Only a present value can be cleared, including zero and false"
    )

    command :set_person_custom_value, "Set a person custom value",
      by: :member,
      source: "GRO-241 v1",
      description: """
      Human members need this grant, crm.edit_person, unrestricted crm.list_person_custom_values,
      crm.list_people, crm.find_person and crm.find_custom_field. Recheck on every retry.
      Refuse changed retries. Under the append lock check availability, definition and
      both revisions against edits, archive and lifecycle changes. Derive subject_id
      from person_id. Advance only this value revision. Seal the closed typed JSON envelope.
      """,
      emits: :custom_value_set,
      rejects: [
        :only_an_active_person,
        :person_custom_field_available,
        :person_custom_field_version_current,
        :person_custom_value_revision_current,
        :person_custom_value_valid
      ],
      from: :active,
      or_rejects: :only_an_active_person do
      field(:field_id, {:id, :custom_field})
      field(:expected_field_version, :integer)
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:subject_id, :id, subject: :person, supplied_by: :host)
      field(:value_json, :string, personal: :subject_id)
      field(:field_available, :boolean, supplied_by: :host)
      field(:field_version_current, :boolean, supplied_by: :host)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_valid, :boolean, supplied_by: :host)
    end

    command :clear_person_custom_value, "Clear a person custom value",
      by: :member,
      source: "GRO-241 v1",
      description: """
      Human members need this grant, crm.edit_person, unrestricted crm.list_person_custom_values,
      crm.list_people, crm.find_person and crm.find_custom_field. Recheck on every retry.
      Refuse changed retries. Under the append lock check availability, definition and
      both revisions against edits, archive and lifecycle changes. Derive subject_id
      from person_id. Advance only this value revision. Require a present value.
      """,
      emits: :custom_value_cleared,
      rejects: [
        :only_an_active_person,
        :person_custom_field_available,
        :person_custom_field_version_current,
        :person_custom_value_revision_current,
        :person_custom_value_present
      ],
      from: :active,
      or_rejects: :only_an_active_person do
      field(:field_id, {:id, :custom_field})
      field(:expected_field_version, :integer)
      field(:expected_revision, :integer)
      field(:expected_lifecycle_revision, :integer)
      field(:subject_id, :id, subject: :person, supplied_by: :host)
      field(:field_available, :boolean, supplied_by: :host)
      field(:field_version_current, :boolean, supplied_by: :host)
      field(:revision_current, :boolean, supplied_by: :host)
      field(:value_present, :boolean, supplied_by: :host)
    end

    command :add_person, "Add a person",
      by: [:member, :mail_sync, :calendar_sync, :workflow],
      creates: true,
      emits: :added,
      rejects: :one_person_per_email do
      field(:name, :full_name, optional: true)
      field(:emails, :emails, optional: true)
      field(:phones, :phones, optional: true)
      field(:job_title, :string, optional: true)
      field(:linkedin_link, :links, optional: true)
      field(:company_id, {:id, :company}, optional: true)
      field(:email_in_use, :boolean, supplied_by: :host)
    end

    command :edit_person, "Change a person's details",
      by: [:member, :workflow],
      emits: :details_changed,
      rejects: [:only_an_active_person, :one_person_per_email],
      from: :active,
      or_rejects: :only_an_active_person do
      field(:name, :full_name, optional: true)
      field(:emails, :emails, optional: true)
      field(:phones, :phones, optional: true)
      field(:job_title, :string, optional: true)
      field(:linkedin_link, :links, optional: true)
      field(:email_in_use, :boolean, supplied_by: :host)
    end

    command :move_person_to_company, "Move a person to a company, or out of one",
      by: [:member, :mail_sync, :calendar_sync],
      emits: :company_changed,
      rejects: :only_an_active_person,
      from: :active,
      or_rejects: :only_an_active_person do
      field(:company_id, {:id, :company}, optional: true)
    end

    command :claim_person_ownership, "Claim ownership of a person",
      by: :member,
      description: """
      Require claim permission on every attempt. Accept only the person ID from the caller.
      Derive the owner from the verified credential subject. Under the append lock, confirm
      that the ownership row exists and has no owner. Only one concurrent claim can succeed.
      """,
      emits: :ownership_claimed,
      rejects: [:only_an_active_person, :only_an_unowned_person],
      from: :active,
      or_rejects: :only_an_active_person do
      field(:owner_id, {:id, :workspace_member}, supplied_by: :host)
      field(:person_unowned, :boolean, supplied_by: :host)
    end

    command :release_person_ownership, "Release ownership of a person",
      by: :member,
      description: """
      Require release permission on every attempt. Accept only the person ID from the caller.
      Derive the owner from the verified credential subject. Under the append lock, confirm
      that the ownership row exists and names that member as the current owner.
      """,
      emits: :ownership_released,
      rejects: [:only_an_active_person, :only_the_person_owner],
      from: :active,
      or_rejects: :only_an_active_person do
      field(:owner_id, {:id, :workspace_member}, supplied_by: :host)
      field(:owns_person, :boolean, supplied_by: :host)
    end

    command(:delete_person, "Delete a person to the trash",
      by: [:member, :workflow],
      emits: :deleted,
      rejects: :only_an_active_person,
      from: :active,
      or_rejects: :only_an_active_person
    )

    command(:restore_person, "Restore a person from the trash",
      by: [:member, :mail_sync, :calendar_sync],
      emits: :restored,
      rejects: :only_a_deleted_person,
      from: :deleted,
      or_rejects: :only_a_deleted_person
    )

    command :destroy_person, "Destroy a person in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_person, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_person do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :custom_value_set, "Person custom value set", source: "GRO-241 v1" do
      field(:subject_id, :id, subject: :person)
      field(:field_id, {:id, :custom_field})
      field(:field_version, :integer)
      field(:revision, :integer)
      field(:lifecycle_revision, :integer)
      field(:value_json, :string, personal: :subject_id)
    end

    event :custom_value_cleared, "Person custom value cleared", source: "GRO-241 v1" do
      field(:subject_id, :id, subject: :person)
      field(:field_id, {:id, :custom_field})
      field(:field_version, :integer)
      field(:revision, :integer)
      field(:lifecycle_revision, :integer)
    end

    event :added, "Person added" do
      field(:subject_id, :id, subject: :person, label: "The person, as their data is erased")
      field(:name, :full_name, optional: true, personal: :subject_id)
      field(:emails, :emails, optional: true, personal: :subject_id)
      field(:phones, :phones, optional: true, personal: :subject_id)
      field(:job_title, :string, optional: true, personal: :subject_id)
      field(:linkedin_link, :links, optional: true, personal: :subject_id)
      field(:company_id, {:id, :company}, optional: true)
    end

    event :details_changed, "Person's details changed" do
      field(:subject_id, :id, subject: :person, label: "The person, as their data is erased")
      field(:name, :full_name, optional: true, personal: :subject_id)
      field(:emails, :emails, optional: true, personal: :subject_id)
      field(:phones, :phones, optional: true, personal: :subject_id)
      field(:job_title, :string, optional: true, personal: :subject_id)
      field(:linkedin_link, :links, optional: true, personal: :subject_id)
    end

    event :company_changed, "Person moved to a company" do
      field(:company_id, {:id, :company}, optional: true)
    end

    event :ownership_claimed, "Ownership claimed", source: "GRO-74 v1" do
      field(:owner_id, {:id, :workspace_member})
    end

    event :ownership_released, "Ownership released", source: "GRO-74 v1" do
      field(:owner_id, {:id, :workspace_member})
    end

    event(:deleted, "Person deleted to the trash")
    event(:restored, "Person restored from the trash")
    event(:destroyed, "Person destroyed for good")
  end

  read_model :people, "People",
    projects: [
      :added,
      :details_changed,
      :company_changed,
      :deleted,
      :restored,
      :destroyed,
      :company_destroyed
    ] do
    field(:person_id, :id, subject: :person)
    field(:name, :full_name, optional: true, personal: :person_id)
    field(:emails, :emails, optional: true, personal: :person_id)
    field(:phones, :phones, optional: true, personal: :person_id)
    field(:job_title, :string, optional: true, personal: :person_id)
    field(:linkedin_link, :links, optional: true, personal: :person_id)
    field(:company_id, {:id, :company}, optional: true)
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  read_model :person_ownership, "Person ownership",
    delivery: :in_transaction,
    projects: [
      :added,
      :ownership_claimed,
      :ownership_released,
      :details_changed,
      :company_changed,
      :deleted,
      :restored,
      :destroyed
    ] do
    field(:person_id, {:id, :person})
    field(:owner_id, {:id, :workspace_member}, optional: true)
  end

  query :find_person_ownership, "A person's owner",
    reads: :person_ownership,
    by: :member,
    returns: :one,
    description: """
    Require both crm.find_person_ownership and crm.find_person for this person on every read.
    Return the person ID and nullable owner ID. People start unassigned. Edits, company moves
    and trash or restoration preserve ownership. Destruction removes the row.
    """ do
    param(:person_id, {:id, :person})
  end

  # Search reads the existing directory rows. Its separate result shape limits what the API sends.
  read_model :person_search_hits, "Person search results", projects: [] do
    field(:kind, {:enum, [:person]})
    field(:id, :id, subject: :person)
    field(:label, :string, personal: :id)
  end

  query :search_people, "Search people by name",
    reads: :person_search_hits,
    by: :member,
    description: """
    Each page requires permission to search and list people and read each matching person.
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

  query :page_people, "Page and sort people",
    reads: :people,
    by: :member,
    description: """
    Recheck permission to page, list and find people on every request. Refuse missing grants
    or unenforceable scopes. Filtering or sorting by company requires company list and find
    access. Validate the whole filter. Invalid bounds, unavailable fields or unsupported
    conditional access yield no rows without reading records. Apply access, trash, filters
    and search in SQL before paging. Sort surnames by normalized last then first name.
    Put nulls last and break every tie by person ID.
    """ do
    param(:page, :integer, optional: true, label: "Page number from 1 to 1,000, default 1")
    param(:page_size, :integer, optional: true, label: "Rows per page from 1 to 100, default 25")

    param(:sort, {:enum, [:surname, :name, :email, :company, :job, :added]},
      optional: true,
      label: "Sort field, default surname"
    )

    param(:dir, {:enum, [:asc, :desc]}, optional: true, label: "Direction, default ascending")
    param(:in_trash, :boolean, optional: true, label: "Trash only when true, default false")

    param(:filter, :string,
      optional: true,
      label:
        "Directory JSON up to 4,096 UTF-8 bytes. Match company_id or job_title by equality or unknown, and job_title by containment."
    )

    param(:q, :string,
      optional: true,
      label:
        "Literal case-insensitive search of permitted names, primary email and job title, up to 128 UTF-8 bytes"
    )
  end

  query :list_people, "People, by name", reads: :people, by: [:member, :workflow] do
    param(:company_id, {:id, :company}, optional: true, label: "Only the people of this company")
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  query :find_person, "A person", reads: :people, by: [:member, :workflow], returns: :one do
    param(:person_id, :id)
  end

  # Twenty deletes a destroyed person's row; here their details are erased from the log as well,
  # which only their data key can undo, and nobody keeps.
  effect(:erase_destroyed_person, "Erase the details of a person destroyed for good",
    handles: :destroyed,
    idempotency: [key: :event_id, owner: :self]
  )

  read_model :person_custom_values, "Person custom value state",
    delivery: :in_transaction,
    projects: [:added, :deleted, :restored, :destroyed, :custom_value_set, :custom_value_cleared] do
    field(:person_id, :id, subject: :person)
    field(:field_id, {:id, :custom_field})
    field(:field_version, :integer)
    field(:revision, :integer)
    field(:lifecycle_revision, :integer)
    field(:status, {:enum, [:never_entered, :set, :cleared]})
    field(:value_json, :string, optional: true, personal: :person_id)
    field(:value_field_version, :integer, optional: true)
  end

  query :list_person_custom_values, "Read current person custom values",
    reads: :person_custom_values,
    by: :member,
    source: "GRO-241 v1",
    description: """
    Human members need unrestricted crm.list_people, crm.find_person and crm.find_custom_field
    and crm.list_person_custom_values on every read. Read one active field of this kind.
    Reject batches outside 1 to 100 unique IDs. Return current field_version and the
    last change's value_field_version separately. Start never entered at revision zero.
    A clear has its own revision and no value. Zero and false remain set. Omit unavailable
    records.
    """ do
    param(:record_ids, :string, label: "One to 100 distinct comma-separated record IDs")
    param(:field_id, {:id, :custom_field})
  end

  read_model :person_custom_value_changes, "Person custom value history",
    delivery: :in_transaction,
    projects: [:added, :deleted, :restored, :destroyed, :custom_value_set, :custom_value_cleared] do
    field(:person_id, :id, subject: :person)
    field(:field_id, {:id, :custom_field})
    field(:field_version, :integer)
    field(:revision, :integer)
    field(:lifecycle_revision, :integer)
    field(:status, {:enum, [:set, :cleared]})
    field(:value_json, :string, optional: true, personal: :person_id)
  end

  query :person_custom_value_history, "Read historical person custom values",
    reads: :person_custom_value_changes,
    by: :member,
    source: "GRO-241 v1",
    description: """
    Human members need unrestricted crm.list_people, crm.find_person and crm.find_custom_field
    and crm.list_person_custom_values on every read. Also require this history grant.
    Include archived fields and link revisions to their original definition versions.
    Read newest first, strictly below the cursor after page one. Retain sealed history
    through replacement, clear and archive until record erasure. Values alone never block archive.
    """ do
    param(:person_id, {:id, :person})
    param(:field_id, {:id, :custom_field})
    param(:cursor, :string, label: "start or the last returned revision")
    param(:limit, :integer, label: "Page size from 1 to 100")
  end

  process_manager :empty_trash, "A person's time in the trash" do
    correlate(:person_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)
    timer(:purge, "The end of its time in the trash", wait: {30, :day}, issues: :destroy_person)
    ends_on(:destroyed)
  end

  scenario "a member sets false on the person at revision one" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})

    command(:set_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      value_json: ~s|{"type":"boolean","value":false}|,
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_valid: true
    })

    expect(:custom_value_set, %{
      subject_id: "person-1",
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      field_version: 1,
      revision: 1,
      lifecycle_revision: 0,
      value_json: ~s|{"type":"boolean","value":false}|
    })
  end

  scenario "a member clears the person value after entering false" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})

    given(:custom_value_set, %{
      subject_id: "person-1",
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      field_version: 1,
      revision: 1,
      lifecycle_revision: 0,
      value_json: ~s|{"type":"boolean","value":false}|
    })

    command(:clear_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 1,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_present: true
    })

    expect(:custom_value_cleared, %{
      subject_id: "person-1",
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      field_version: 1,
      revision: 2,
      lifecycle_revision: 0
    })
  end

  scenario "an archived field refuses a person value" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})

    command(:set_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      value_json: ~s|{"type":"boolean","value":false}|,
      field_available: false,
      field_version_current: true,
      revision_current: true,
      value_valid: true
    })

    rejected(:person_custom_field_available)
  end

  scenario "a changed field definition invalidates the person edit" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})

    command(:set_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      value_json: ~s|{"type":"boolean","value":false}|,
      field_available: true,
      field_version_current: false,
      revision_current: true,
      value_valid: true
    })

    rejected(:person_custom_field_version_current)
  end

  scenario "restoring the person invalidates an open value edit" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:deleted)
    given(:restored)

    command(:set_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      value_json: ~s|{"type":"boolean","value":false}|,
      field_available: true,
      field_version_current: true,
      revision_current: false,
      value_valid: true
    })

    rejected(:person_custom_value_revision_current)
  end

  scenario "a null value fails the person field rules" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})

    command(:set_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      value_json: ~s|{"type":"boolean","value":null}|,
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_valid: false
    })

    rejected(:person_custom_value_valid)
  end

  scenario "a never entered person value cannot be cleared" do
    actor(:member)
    given(:added, %{person_id: "person-1", subject_id: "person-1"})

    command(:clear_person_custom_value, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_field_version: 1,
      expected_revision: 0,
      expected_lifecycle_revision: 0,
      subject_id: "person-1",
      field_available: true,
      field_version_current: true,
      revision_current: true,
      value_present: false
    })

    rejected(:person_custom_value_present)
  end

  scenario "a member adds a person" do
    command(:add_person, %{
      person_id: "person-brian",
      name: %{first_name: "Brian", last_name: "Chesky"},
      emails: %{primary_email: "brian@airbnb.com"},
      company_id: "company-airbnb",
      email_in_use: false
    })

    expect(:added, %{
      subject_id: "person-brian",
      name: %{first_name: "Brian", last_name: "Chesky"},
      company_id: "company-airbnb"
    })
  end

  scenario "a person is not added with an email another person has" do
    command(:add_person, %{emails: %{primary_email: "brian@airbnb.com"}, email_in_use: true})
    rejected(:one_person_per_email)
  end

  scenario "a member changes a person's details" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian"})

    command(:edit_person, %{
      job_title: "CEO",
      name: %{first_name: "Brian", last_name: "Chesky"},
      email_in_use: false
    })

    expect(:details_changed, %{subject_id: "person-brian", job_title: "CEO"})
  end

  scenario "a person in the trash is not changed" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian"})
    given(:deleted)
    command(:edit_person, %{job_title: "CEO", email_in_use: false})
    rejected(:only_an_active_person)
  end

  scenario "a member moves a person to a company" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian"})
    command(:move_person_to_company, %{company_id: "company-airbnb"})
    expect(:company_changed, %{company_id: "company-airbnb"})
  end

  scenario "a member claims an unowned person", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    command(:claim_person_ownership, %{owner_id: "member-1", person_unowned: true})
    expect(:ownership_claimed, %{owner_id: "member-1"})
  end

  scenario "another member cannot take an owned person", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    command(:claim_person_ownership, %{owner_id: "member-2", person_unowned: false})
    rejected(:only_an_unowned_person)
  end

  scenario "the owner cannot claim the same person twice", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    command(:claim_person_ownership, %{owner_id: "member-1", person_unowned: false})
    rejected(:only_an_unowned_person)
  end

  scenario "the owner releases a person", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    command(:release_person_ownership, %{owner_id: "member-1", owns_person: true})
    expect(:ownership_released, %{owner_id: "member-1"})
  end

  scenario "another member cannot release a person", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    command(:release_person_ownership, %{owner_id: "member-2", owns_person: false})
    rejected(:only_the_person_owner)
  end

  scenario "a release cannot be repeated", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    given(:ownership_released, %{person_id: "person-1", owner_id: "member-1"})
    command(:release_person_ownership, %{owner_id: "member-1", owns_person: false})
    rejected(:only_the_person_owner)
  end

  scenario "a person in the trash cannot be claimed", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:deleted, %{person_id: "person-1"})
    command(:claim_person_ownership, %{owner_id: "member-1", person_unowned: true})
    rejected(:only_an_active_person)
  end

  scenario "a person in the trash cannot be released", actor: :member do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    given(:deleted, %{person_id: "person-1"})
    command(:release_person_ownership, %{owner_id: "member-1", owns_person: true})
    rejected(:only_an_active_person)
  end

  scenario "a person with no ownership history starts unassigned" do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    query(:find_person_ownership, %{person_id: "person-1"})
    answers(%{person_id: "person-1", owner_id: nil})
  end

  scenario "a member finds the owner of the requested person" do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    given(:added, %{person_id: "person-2", subject_id: "person-2"})
    query(:find_person_ownership, %{person_id: "person-1"})
    answers(%{person_id: "person-1", owner_id: "member-1"})
  end

  scenario "edits, moves and a round trip through the trash preserve ownership" do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    given(:details_changed, %{person_id: "person-1", subject_id: "person-1", job_title: "Lead"})
    given(:company_changed, %{person_id: "person-1", company_id: "company-2"})
    given(:deleted, %{person_id: "person-1"})
    given(:restored, %{person_id: "person-1"})
    query(:find_person_ownership, %{person_id: "person-1"})
    answers(%{person_id: "person-1", owner_id: "member-1"})
  end

  scenario "a released person has no owner" do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    given(:ownership_released, %{person_id: "person-1", owner_id: "member-1"})
    query(:find_person_ownership, %{person_id: "person-1"})
    answers(%{person_id: "person-1", owner_id: nil})
  end

  scenario "destruction removes the ownership row" do
    given(:added, %{person_id: "person-1", subject_id: "person-1"})
    given(:ownership_claimed, %{person_id: "person-1", owner_id: "member-1"})
    given(:deleted, %{person_id: "person-1"})
    given(:destroyed, %{person_id: "person-1"})
    query(:find_person_ownership, %{person_id: "person-1"})
    answers(nil)
  end

  scenario "a member deletes a person to the trash" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian"})
    command(:delete_person)
    expect(:deleted)
  end

  scenario "a member restores a person from the trash" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian"})
    given(:deleted)
    command(:restore_person)
    expect(:restored)
  end

  scenario "an active person is not restored" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian"})
    command(:restore_person)
    rejected(:only_a_deleted_person)
  end

  scenario "the people of a company, by name" do
    given(:added, %{
      person_id: "person-nathan",
      subject_id: "person-nathan",
      name: %{first_name: "Nathan", last_name: "Blecharczyk"},
      company_id: "company-airbnb"
    })

    given(:added, %{
      person_id: "person-brian",
      subject_id: "person-brian",
      name: %{first_name: "Brian", last_name: "Chesky"},
      company_id: "company-airbnb"
    })

    given(:added, %{
      person_id: "person-patrick",
      subject_id: "person-patrick",
      name: %{first_name: "Patrick", last_name: "Collison"},
      company_id: "company-stripe"
    })

    query(:list_people, %{company_id: "company-airbnb"})
    answers([%{person_id: "person-brian"}, %{person_id: "person-nathan"}])
  end

  scenario "one person" do
    given(:added, %{person_id: "person-brian", subject_id: "person-brian", job_title: "CEO"})
    query(:find_person, %{person_id: "person-brian"})
    answers(%{job_title: "CEO"})
  end

  scenario "a member destroys a person in the trash for good" do
    actor(:member)
    given(:added, %{subject_id: "person-1", name: %{first_name: "Brian"}})
    given(:deleted)
    command(:destroy_person)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy a person deleted again" do
    actor(:member)
    given(:added, %{subject_id: "person-1", name: %{first_name: "Brian"}})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_person)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy a person deleted again" do
    actor(:member)
    given(:added, %{subject_id: "person-1", name: %{first_name: "Brian"}})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_person, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "a person not in the trash is not destroyed" do
    actor(:member)
    given(:added, %{subject_id: "person-1", name: %{first_name: "Brian"}})
    command(:destroy_person)
    rejected(:only_a_deleted_person)
  end

  scenario "a person deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{person_id: "person-1"})
    sets(:purge)
  end

  scenario "a person restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{person_id: "person-1"})
    on(:restored, %{person_id: "person-1"})
    cancels(:purge)
  end

  scenario "a person deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{person_id: "person-1"})
    given(:restored, %{person_id: "person-1"})
    on(:deleted, %{person_id: "person-1"})
    sets(:purge)
  end

  scenario "a person left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{person_id: "person-1"})
    on(:purge)
    issues(:destroy_person, %{person_id: "person-1"})
  end

  scenario "a person destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{person_id: "person-1"})
    on(:destroyed, %{person_id: "person-1"})
    ended(true)
  end

  scenario "the people of a company destroyed for good work nowhere" do
    given(:added, %{person_id: "person-1", subject_id: "person-1", company_id: "company-a"})
    given(:company_destroyed, %{company_id: "company-a"})
    query(:list_people)
    answers([%{person_id: "person-1", company_id: nil}])
  end

  scenario "the mailbox import adds a person it met in a work email" do
    actor(:mail_sync)

    command(:add_person, %{
      name: %{first_name: "Brian", last_name: "Chesky"},
      emails: %{primary_email: "brian@airbnb.com"},
      company_id: "company-airbnb",
      email_in_use: false
    })

    expect(:added, %{company_id: "company-airbnb"})
  end

  scenario "the calendar import restores a person it meets again" do
    actor(:calendar_sync)
    given(:added, %{subject_id: "person-1", emails: %{primary_email: "brian@airbnb.com"}})
    given(:deleted)
    command(:restore_person)
    expect(:restored)
  end

  scenario "the mailbox import moves a person without a company to their work domain's" do
    actor(:mail_sync)
    given(:added, %{subject_id: "person-1", emails: %{primary_email: "brian@airbnb.com"}})
    command(:move_person_to_company, %{company_id: "company-airbnb"})
    expect(:company_changed, %{company_id: "company-airbnb"})
  end

  scenario "a workflow's step: add person" do
    actor(:workflow)
    command(:add_person, %{name: %{first_name: "Brian"}, email_in_use: false})
    expect(:added)
  end

  scenario "a workflow's step: edit person" do
    actor(:workflow)
    given(:added, %{subject_id: "person-1", name: %{first_name: "Brian"}})
    command(:edit_person, %{job_title: "CEO", email_in_use: false})
    expect(:details_changed)
  end

  scenario "a workflow's step: delete person" do
    actor(:workflow)
    given(:added, %{subject_id: "person-1", name: %{first_name: "Brian"}})
    command(:delete_person)
    expect(:deleted)
  end
end

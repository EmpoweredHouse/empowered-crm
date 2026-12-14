defmodule Crm.Contracts.CustomFields do
  @moduledoc """
  Field administrators manage definitions in Settings. Each accepted change
  retains a complete version of workspace configuration, including constraints
  as JSON. Names, help text and choice labels are schema metadata. Keep personal
  data and record values out of them. Never infer earlier versions on replay.

  A member needs the requested query and unrestricted list and find for the
  record kind, including for historical versions. Administration gives no
  record access. Directory use also requires page and applicable relationship
  grants. Recheck permissions on every use and retry.

  A shared Companies or People column requires current shared view grants and
  find_custom_field for an active field of that kind. Only its opaque ID goes in
  the sealed definition. Values remain unavailable pending GRO-241. No private
  copy, filter or sort. Serialize reference changes and archive under the same
  lock. Check all active references independently of viewer access. Loss of edit
  rights leaves the block until authorized author repair, withdrawal or erasure.
  Unverifiable dependencies block archive. No override or hidden view details.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :directory, id: "crm.custom_fields"

  aggregate :custom_field, "Custom field" do
    identity(:field_id)

    lifecycle do
      status(:active, "Active")
      status(:archived, "Archived", final: true)
      initial(:active, on: :defined)
      transition(:active, :archived, :archived)
    end

    state do
      field(:record_kind, :custom_record_kind, optional: true)
      field(:key, :string, optional: true)
      field(:name, :string, optional: true)
      field(:description, :string, optional: true)
      field(:field_type, :custom_field_type, optional: true)
      field(:constraints, :string, optional: true)
      field(:read_scope, :string, optional: true)
      field(:edit_scope, :string, optional: true)
      field(:version, :integer, optional: true)
    end

    invariant(
      :supported_field_kind,
      "Only companies, people and opportunities support text, number, money, boolean, date and single choice fields"
    )

    invariant(
      :unique_field_key,
      "Each key is reserved within its record kind, even after archival, and cannot replace a system key"
    )

    invariant(:unique_field_name, "Normalized field names are unique within each record kind")

    invariant(
      :valid_field_constraints,
      "Constraints match the type and a single choice needs at least two unique stable options"
    )

    invariant(
      :immutable_field_identity,
      "A field ID permanently identifies one record kind, key and type and cannot be defined again"
    )

    invariant(
      :compatible_field_revision,
      "A revision preserves the meaning of historical definitions and stable option IDs"
    )

    invariant(:current_field_version, "Changes require the latest version and advance it by one")

    invariant(:active_custom_field, "Only active fields can be revised or archived")

    invariant(
      :permitted_field_access,
      "Only explicit grants can restrict field access and no preset can extend EHOS permissions"
    )

    invariant(
      :no_unresolved_field_dependencies,
      "Archive requires proof that no unresolved view or metric depends on this field"
    )

    command :define_custom_field, "Define a field at version one",
      by: :field_admin,
      emits: :defined,
      rejects: [
        :supported_field_kind,
        :unique_field_key,
        :unique_field_name,
        :valid_field_constraints,
        :immutable_field_identity,
        :permitted_field_access
      ] do
      field(:record_kind, :string)
      field(:key, :string)
      field(:name, :string)
      field(:description, :string, optional: true)
      field(:field_type, :string)
      field(:constraints, :string)
      field(:read_scope, :string)
      field(:edit_scope, :string)
      field(:key_available, :boolean, supplied_by: :host)
      field(:name_available, :boolean, supplied_by: :host)
    end

    command :revise_custom_field, "Revise the active definition",
      by: :field_admin,
      emits: :revised,
      rejects: [
        :unique_field_name,
        :valid_field_constraints,
        :compatible_field_revision,
        :current_field_version,
        :active_custom_field,
        :permitted_field_access
      ],
      from: :active,
      or_rejects: :active_custom_field do
      field(:expected_version, :integer)
      field(:name, :string)
      field(:description, :string, optional: true)
      field(:constraints, :string)
      field(:read_scope, :string)
      field(:edit_scope, :string)
      field(:name_available, :boolean, supplied_by: :host)
    end

    command :archive_custom_field, "Archive an unreferenced field and retain its history",
      by: :field_admin,
      emits: :archived,
      rejects: [:current_field_version, :active_custom_field, :no_unresolved_field_dependencies],
      from: :active,
      or_rejects: :active_custom_field do
      field(:expected_version, :integer)
      field(:dependencies_clear, :boolean, supplied_by: :host)
    end

    event :archived, "Custom field archived", source: "GRO-240 v2" do
      field(:record_kind, :custom_record_kind)
      field(:key, :string)
      field(:name, :string)
      field(:description, :string, optional: true)
      field(:field_type, :custom_field_type)
      field(:constraints, :string)
      field(:read_scope, :string)
      field(:edit_scope, :string)
      field(:version, :integer)
    end

    event :defined, "Custom field defined", source: "GRO-240 v2" do
      field(:record_kind, :custom_record_kind)
      field(:key, :string)
      field(:name, :string)
      field(:description, :string, optional: true)
      field(:field_type, :custom_field_type)
      field(:constraints, :string)
      field(:read_scope, :string)
      field(:edit_scope, :string)
      field(:version, :integer)
    end

    event :revised, "Custom field revised", source: "GRO-240 v2" do
      field(:record_kind, :custom_record_kind)
      field(:key, :string)
      field(:name, :string)
      field(:description, :string, optional: true)
      field(:field_type, :custom_field_type)
      field(:constraints, :string)
      field(:read_scope, :string)
      field(:edit_scope, :string)
      field(:version, :integer)
    end
  end

  read_model :custom_fields, "Current field definitions",
    delivery: :in_transaction,
    projects: [:defined, :revised, :archived] do
    field(:field_id, {:id, :custom_field})
    field(:record_kind, :custom_record_kind)
    field(:key, :string)
    field(:name, :string)
    field(:description, :string, optional: true)
    field(:field_type, :custom_field_type)
    field(:constraints, :string)
    field(:read_scope, :string)
    field(:edit_scope, :string)
    field(:version, :integer)
    field(:status, :custom_field_status)
  end

  read_model :custom_field_versions, "Every field version including the archive snapshot",
    delivery: :in_transaction,
    projects: [:defined, :revised, :archived] do
    field(:field_id, {:id, :custom_field})
    field(:record_kind, :custom_record_kind)
    field(:key, :string)
    field(:name, :string)
    field(:description, :string, optional: true)
    field(:field_type, :custom_field_type)
    field(:constraints, :string)
    field(:read_scope, :string)
    field(:edit_scope, :string)
    field(:version, :integer)
    field(:status, :custom_field_status)
  end

  read_model :field_dependencies,
             "Field identities with blocked or clear status determined at read time",
             delivery: :in_transaction,
             projects: [:defined, :revised, :archived] do
    field(:field_id, {:id, :custom_field})
    field(:status, :field_dependency_status)
  end

  query :list_custom_fields,
        "Page current definitions by kind and status with unrestricted list and find access",
        reads: :custom_fields,
        by: :member do
    param(:record_kind, :custom_record_kind)
    param(:status, :custom_field_status)
    param(:cursor, :string)
    param(:limit, :integer)
  end

  query :find_custom_field,
        "Read the latest or a specified version with unrestricted list and find access for its kind",
        reads: :custom_field_versions,
        by: :member,
        returns: :one do
    param(:field_id, {:id, :custom_field})
    param(:version, :integer, optional: true)
  end

  query :custom_field_dependencies,
        "Check only whether archive is blocked or clear for the requested field",
        reads: :field_dependencies,
        by: :field_admin,
        returns: :one do
    param(:field_id, {:id, :custom_field})
  end

  scenario "an administrator defines a company segment with three stable options" do
    command(:define_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: "company",
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: "single_choice",
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      key_available: true,
      name_available: true
    })

    expect(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })
  end

  scenario "renaming the segment preserves its key and option identities at version two" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    command(:revise_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_version: 1,
      name: "Market segment",
      description: "Customer segment",
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      name_available: true
    })

    expect(:revised, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Market segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 2
    })
  end

  scenario "the independent verification field can be archived with its definition intact" do
    given(:defined, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      record_kind: :company,
      key: "verified",
      name: "Verified",
      description: "Verification flag",
      field_type: :boolean,
      constraints: ~s|{}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    command(:archive_custom_field, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      expected_version: 1,
      dependencies_clear: true
    })

    expect(:archived, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      record_kind: :company,
      key: "verified",
      name: "Verified",
      description: "Verification flag",
      field_type: :boolean,
      constraints: ~s|{}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 2
    })
  end

  scenario "a formula is not a supported company field type" do
    command(:define_custom_field, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      record_kind: "company",
      key: "verified",
      name: "Verified",
      description: "Verification flag",
      field_type: "formula",
      constraints: ~s|{}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      key_available: true,
      name_available: true
    })

    rejected(:supported_field_kind)
  end

  scenario "a second company field cannot take the reserved segment key" do
    command(:define_custom_field, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      record_kind: "company",
      key: "segment",
      name: "Verified",
      description: "Verification flag",
      field_type: "boolean",
      constraints: ~s|{}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      key_available: false,
      name_available: true
    })

    rejected(:unique_field_key)
  end

  scenario "a second company field cannot reuse Segment with different casing" do
    command(:define_custom_field, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      record_kind: "company",
      key: "verified",
      name: "SEGMENT",
      description: "Verification flag",
      field_type: "boolean",
      constraints: ~s|{}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      key_available: true,
      name_available: false
    })

    rejected(:unique_field_name)
  end

  scenario "a single choice with just one option is invalid" do
    command(:define_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: "company",
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: "single_choice",
      constraints: ~s|{"options":[{"id":"small","label":"Small"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      key_available: true,
      name_available: true
    })

    rejected(:valid_field_constraints)
  end

  scenario "an existing segment ID cannot be redefined as a verification flag" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    command(:define_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: "company",
      key: "verified",
      name: "Verified",
      description: "Verification flag",
      field_type: "boolean",
      constraints: ~s|{}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      key_available: true,
      name_available: true
    })

    rejected(:immutable_field_identity)
  end

  scenario "a revision cannot discard a stable option even when two remain" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    command(:revise_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_version: 1,
      name: "Market segment",
      description: "Customer segment",
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      name_available: true
    })

    rejected(:compatible_field_revision)
  end

  scenario "a stale rename cannot overwrite version two" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    given(:revised, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Market segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 2
    })

    command(:revise_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_version: 1,
      name: "Sales segment",
      description: "Customer segment",
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      name_available: true
    })

    rejected(:current_field_version)
  end

  scenario "an archived segment cannot be revised at its latest version" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    given(:archived, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 2
    })

    command(:revise_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_version: 2,
      name: "Market segment",
      description: "Customer segment",
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      name_available: true
    })

    rejected(:active_custom_field)
  end

  scenario "a workspace wide audience cannot replace explicit read grants" do
    command(:define_custom_field, %{
      field_id: "0441a9c5-a961-44de-ba89-50ab5db8a5fb",
      record_kind: "company",
      key: "verified",
      name: "Verified",
      description: "Verification flag",
      field_type: "boolean",
      constraints: ~s|{}|,
      read_scope: "everyone",
      edit_scope: "explicit_grants",
      key_available: true,
      name_available: true
    })

    rejected(:permitted_field_access)
  end

  scenario "an active shared Companies column blocks archive of the segment it references" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    command(:archive_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      expected_version: 1,
      dependencies_clear: false
    })

    rejected(:no_unresolved_field_dependencies)
  end

  scenario "without a credential the company catalogue is empty" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    query(:list_custom_fields, %{
      record_kind: :company,
      status: :active,
      cursor: "start",
      limit: 25
    })

    answers([])
  end

  scenario "without a credential a known version remains private" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    query(:find_custom_field, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      version: 1
    })

    answers(nil)
  end

  scenario "without an administrator credential even dependency status is private" do
    given(:defined, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19",
      record_kind: :company,
      key: "segment",
      name: "Segment",
      description: "Customer segment",
      field_type: :single_choice,
      constraints:
        ~s|{"options":[{"id":"small","label":"Small"},{"id":"medium","label":"Medium"},{"id":"large","label":"Large"}]}|,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      version: 1
    })

    query(:custom_field_dependencies, %{
      field_id: "6a350ae8-9194-47b6-a682-1f808ef95c19"
    })

    answers(nil)
  end
end

defmodule Crm.Contracts.WorkspaceDirectoryViews do
  @moduledoc """
  A published directory view has a generated name and shares only a definition.
  Every read and retry rechecks the viewer's unrestricted directory, relationship
  and field grants before recomputing results. An unreadable or outdated definition
  pauses results until a successful recheck. Losing edit access leaves publication
  in place. Only its author with the relevant grant can revise or withdraw it.

  Each change checks the revision and appends under the same lock. A submission
  keeps its actor and payload across retries. A duplicate receipt requires a check
  against that submission and a fresh authorized read.

  The event type and time, author, identity, directory and revision form the audit
  trail. Withdrawal removes the current row. Author erasure also makes every sealed
  definition unreadable, so replay skips erased definitions and never restores them.
  """

  use EhosContract.Contract,
    domain: Crm.Domain,
    context: :directory,
    id: "crm.workspace_directory_views"

  aggregate :workspace_directory_view, "Workspace directory view" do
    identity(:workspace_view_id, generated: :uuid)

    lifecycle do
      status(:active, "Published")
      status(:withdrawn, "Withdrawn", final: true)
      initial(:active, on: :workspace_view_published)
      transition(:active, :workspace_view_withdrawn, :withdrawn)
    end

    state do
      field(:author_id, :id, optional: true)
      field(:kind, :workspace_view_kind, optional: true)
      field(:revision, :integer, optional: true)
    end

    invariant(
      :workspace_view_author_only,
      "Only the original author may revise or withdraw a view"
    )

    invariant(:workspace_view_is_active, "A withdrawn view cannot be changed or republished")

    invariant(
      :workspace_view_revision_is_current,
      "A change must match the current revision and advance it by one"
    )

    invariant(
      :workspace_view_definition_is_safe,
      "A canonical v1 definition contains only ordered columns, sort, direction and bounded AND/OR filters with value-free unknown predicates"
    )

    invariant(
      :workspace_view_definition_is_available,
      "The author needs current unrestricted page, list, find and applicable relationship and field access in the original directory"
    )

    command :publish_workspace_view, "Publish a workspace view at revision one",
      by: :member,
      creates: true,
      emits: :workspace_view_published,
      rejects: [:workspace_view_definition_is_safe, :workspace_view_definition_is_available] do
      field(:kind, :workspace_view_kind)
      field(:definition, :string)
      field(:author_id, :id, supplied_by: :host, label: "The verified member")
      field(:definition_available, :boolean, supplied_by: :host)
    end

    command :revise_workspace_view, "Replace the definition in the same directory",
      by: :member,
      emits: :workspace_view_revised,
      rejects: [
        :workspace_view_author_only,
        :workspace_view_is_active,
        :workspace_view_revision_is_current,
        :workspace_view_definition_is_safe,
        :workspace_view_definition_is_available
      ],
      from: :active,
      or_rejects: :workspace_view_is_active do
      actor_is(:author_id, or_rejects: :workspace_view_author_only)
      field(:expected_revision, :integer)
      field(:definition, :string)
      field(:definition_available, :boolean, supplied_by: :host)
    end

    command :withdraw_workspace_view, "Withdraw a view even when its definition no longer works",
      by: :member,
      emits: :workspace_view_withdrawn,
      rejects: [
        :workspace_view_author_only,
        :workspace_view_is_active,
        :workspace_view_revision_is_current
      ],
      from: :active,
      or_rejects: :workspace_view_is_active do
      actor_is(:author_id, or_rejects: :workspace_view_author_only)
      field(:expected_revision, :integer)
    end

    event :workspace_view_published, "Workspace view published", source: "GRO-91 v1" do
      field(:author_id, :id, subject: :workspace_member)
      field(:kind, :workspace_view_kind)
      field(:revision, :integer)
      field(:definition, :string, personal: :author_id)
    end

    event :workspace_view_revised, "Workspace view revised", source: "GRO-91 v1" do
      field(:author_id, :id, subject: :workspace_member)
      field(:kind, :workspace_view_kind)
      field(:revision, :integer)
      field(:definition, :string, personal: :author_id)
    end

    event :workspace_view_withdrawn, "Workspace view withdrawn", source: "GRO-91 v1" do
      field(:author_id, :id, subject: :workspace_member)
      field(:kind, :workspace_view_kind)
      field(:revision, :integer)
    end
  end

  read_model :workspace_views, "Current workspace views",
    delivery: :in_transaction,
    projects: [:workspace_view_published, :workspace_view_revised, :workspace_view_withdrawn] do
    field(:workspace_view_id, {:id, :workspace_directory_view})
    field(:author_id, :id, subject: :workspace_member)
    field(:kind, :workspace_view_kind)
    field(:revision, :integer)
    field(:definition, :string, personal: :author_id)
    field(:changed_at, :timestamp)
  end

  query :list_workspace_views,
        "A bounded page of current views ordered by view ID under the viewer's current directory and field grants",
        reads: :workspace_views,
        by: :member do
    param(:kind, :workspace_view_kind)
    param(:page, :integer)
    param(:page_size, :integer)
  end

  query :find_workspace_view,
        "The current definition under the viewer's current directory and field grants",
        reads: :workspace_views,
        by: :member,
        returns: :one do
    param(:workspace_view_id, {:id, :workspace_directory_view})
  end

  scenario "a member publishes companies missing a domain" do
    command(:publish_workspace_view, %{
      kind: :company,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|,
      author_id: "member-anna",
      definition_available: true
    })

    expect(:workspace_view_published, %{
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })
  end

  scenario "the author revises the sort at revision one", actor: :member, as: "member-anna" do
    given(:workspace_view_published, %{
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    command(:revise_workspace_view, %{
      expected_revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"domain","version":1}|,
      definition_available: true
    })

    expect(:workspace_view_revised, %{
      author_id: "member-anna",
      kind: :company,
      revision: 2,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"domain","version":1}|
    })
  end

  scenario "the author withdraws the publication at revision one",
    actor: :member,
    as: "member-anna" do
    given(:workspace_view_published, %{
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    command(:withdraw_workspace_view, %{expected_revision: 1})

    expect(:workspace_view_withdrawn, %{author_id: "member-anna", kind: :company, revision: 2})
  end

  scenario "another member cannot revise the publication", actor: :member, as: "member-ben" do
    given(:workspace_view_published, %{
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    command(:revise_workspace_view, %{
      expected_revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"domain","version":1}|,
      definition_available: true
    })

    rejected(:workspace_view_author_only)
  end

  scenario "withdrawal permanently closes the view", actor: :member, as: "member-anna" do
    given(:workspace_view_published, %{
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    given(:workspace_view_withdrawn, %{author_id: "member-anna", kind: :company, revision: 2})

    command(:revise_workspace_view, %{
      expected_revision: 2,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"domain","version":1}|,
      definition_available: true
    })

    rejected(:workspace_view_is_active)
  end

  scenario "an author cannot overwrite a newer revision", actor: :member, as: "member-anna" do
    given(:workspace_view_published, %{
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    given(:workspace_view_revised, %{
      author_id: "member-anna",
      kind: :company,
      revision: 2,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"domain","version":1}|
    })

    command(:withdraw_workspace_view, %{expected_revision: 1})

    rejected(:workspace_view_revision_is_current)
  end

  scenario "a literal in one OR branch invalidates the whole definition" do
    command(:publish_workspace_view, %{
      kind: :company,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"or":[{"field":"domain_name","op":"unknown"},{"field":"name","op":"eq","value":"Private"}]},"sort":"name","version":1}|,
      author_id: "member-anna",
      definition_available: true
    })

    rejected(:workspace_view_definition_is_safe)
  end

  scenario "a member cannot publish an unavailable relationship" do
    command(:publish_workspace_view, %{
      kind: :person,
      definition:
        ~s|{"columns":["name","company"],"dir":"asc","filter":{"field":"company_id","op":"unknown"},"sort":"company","version":1}|,
      author_id: "member-anna",
      definition_available: false
    })

    rejected(:workspace_view_definition_is_available)
  end

  scenario "without a viewer credential the catalogue discloses no views" do
    given(:workspace_view_published, %{
      workspace_view_id: "view-1",
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    query(:list_workspace_views, %{kind: :company, page: 1, page_size: 25})

    answers([])
  end

  scenario "without a viewer credential a known ID discloses no definition" do
    given(:workspace_view_published, %{
      workspace_view_id: "view-1",
      author_id: "member-anna",
      kind: :company,
      revision: 1,
      definition:
        ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|
    })

    query(:find_workspace_view, %{workspace_view_id: "view-1"})

    answers(nil)
  end
end

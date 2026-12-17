defmodule Crm.Contracts.OpportunityViews do
  @moduledoc """
  A member saves a privately held opportunity filter. Only the author can replace
  its filters and sharing choice together at the expected revision. Sharing lets
  other members use the definition without granting any rights to records.

  Each operation needs its own current grant and unrestricted list and find
  grants for opportunities and, when referenced, companies. Check access again
  on every read and retry. A retry keeps the original actor, payload and key.
  Verify a duplicate receipt against that submission and reload current authorized
  state without appending another revision.

  Events and the current projection seal the canonical definition under the
  author's key. Rebuild in order, skipping erased definitions without recreating
  keys. Generate labels from the view identity. Resolve membership at read time
  without storing matches or changing earlier review evidence.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :pipeline, id: "crm.opportunity_views"

  aggregate :saved_opportunity_view, "Saved opportunity view" do
    identity(:opportunity_view_id, generated: :uuid)

    state do
      field(:author_id, :id, optional: true)
      field(:revision, :integer, optional: true)
    end

    invariant(:opportunity_view_author_only, "Only the original author may revise a view")

    invariant(
      :opportunity_view_revision_current,
      "A revision must match the current version and advance it by one"
    )

    invariant(
      :opportunity_view_definition_safe,
      "A definition contains only one or more distinct opportunity stages and an optional company ID"
    )

    invariant(
      :opportunity_view_definition_available,
      "The author needs current unrestricted access to the operation, opportunities and any referenced company"
    )

    command :save_opportunity_view, "Save an opportunity view at revision one",
      by: :member,
      creates: true,
      emits: :opportunity_view_saved,
      rejects: [:opportunity_view_definition_safe, :opportunity_view_definition_available] do
      field(:definition, :string, label: "Canonical JSON with stages and optional company_id")

      field(:shared, :boolean,
        optional: true,
        label: "Share with the workspace, private by default"
      )

      field(:author_id, :id, supplied_by: :host, label: "The authenticated member")
      field(:definition_available, :boolean, supplied_by: :host)
    end

    command :revise_opportunity_view, "Replace the filters and sharing choice together",
      by: :member,
      emits: :opportunity_view_revised,
      rejects: [
        :opportunity_view_author_only,
        :opportunity_view_revision_current,
        :opportunity_view_definition_safe,
        :opportunity_view_definition_available
      ] do
      actor_is(:author_id, or_rejects: :opportunity_view_author_only)
      field(:expected_revision, :integer)
      field(:definition, :string, label: "Canonical JSON with stages and optional company_id")
      field(:shared, :boolean)
      field(:definition_available, :boolean, supplied_by: :host)
    end

    event :opportunity_view_saved, "Opportunity view saved", source: "GRO-279 v1" do
      field(:author_id, :id, subject: :workspace_member)
      field(:revision, :integer)
      field(:definition, :string, personal: :author_id)
      field(:shared, :boolean)
    end

    event :opportunity_view_revised, "Opportunity view revised", source: "GRO-279 v1" do
      field(:author_id, :id, subject: :workspace_member)
      field(:revision, :integer)
      field(:definition, :string, personal: :author_id)
      field(:shared, :boolean)
    end
  end

  read_model :opportunity_views, "Current opportunity views",
    delivery: :in_transaction,
    projects: [:opportunity_view_saved, :opportunity_view_revised] do
    field(:opportunity_view_id, {:id, :saved_opportunity_view})
    field(:label, :string, label: "Generated view label")
    field(:author_id, :id, subject: :workspace_member)
    field(:revision, :integer)
    field(:definition, :string, personal: :author_id)
    field(:shared, :boolean)
  end

  query :list_opportunity_views, "List my own and shared opportunity views",
    reads: :opportunity_views,
    by: :member,
    source: "GRO-279 v1",
    description: """
    Before pagination check current visibility and unrestricted grants for this
    query, opportunity list and find, and company list and find where referenced.
    Only the author sees private views. Return current definitions in view ID
    order. Distinguish denial or unavailability from a valid empty page.
    """ do
    param(:page, :integer)
    param(:page_size, :integer)
  end

  read_model :opportunity_view_resolution, "Current matches for an opportunity view",
    projects: [] do
    field(:opportunity_view_id, {:id, :saved_opportunity_view})
    field(:author_id, :id, subject: :workspace_member)
    field(:revision, :integer)
    field(:definition, :string, personal: :author_id)
    field(:opportunity_ids, {:list, :id})
    field(:resolved_at, :timestamp, label: "UTC time of the authorized snapshot")
  end

  query :resolve_opportunity_view, "Resolve an opportunity view against current deals",
    reads: :opportunity_view_resolution,
    by: :member,
    returns: :one,
    source: "GRO-279 v1",
    description: """
    In one consistent snapshot require author or shared visibility and current
    unrestricted grants for this query, opportunity list and find, and company
    list and find where referenced. Match any selected stage and the specified
    company if present. Exclude trash. Include each current match once, including
    newly matching deals. Search and sort stay local. No matches gives a dated
    revision with an empty ID list. Denial or unavailability gives no snapshot.
    """ do
    param(:opportunity_view_id, {:id, :saved_opportunity_view})
  end

  scenario "a new view is private unless the member shares it", actor: :member do
    command(:save_opportunity_view, %{
      definition: ~s|{"stages":["proposal"]}|,
      author_id: "member-anna",
      definition_available: true
    })

    expect(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false
    })
  end

  scenario "a member explicitly shares a view for two stages at one company", actor: :member do
    command(:save_opportunity_view, %{
      definition:
        ~s|{"company_id":"22222222-2222-4222-8222-222222222222","stages":["meeting","proposal"]}|,
      shared: true,
      author_id: "member-anna",
      definition_available: true
    })

    expect(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition:
        ~s|{"company_id":"22222222-2222-4222-8222-222222222222","stages":["meeting","proposal"]}|,
      shared: true
    })
  end

  scenario "the author expands the filter and shares it in one revision",
    actor: :member,
    as: "member-anna" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false
    })

    command(:revise_opportunity_view, %{
      expected_revision: 1,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true,
      definition_available: true
    })

    expect(:opportunity_view_revised, %{
      author_id: "member-anna",
      revision: 2,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true
    })
  end

  scenario "the author makes the same filter private again", actor: :member, as: "member-anna" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false
    })

    given(:opportunity_view_revised, %{
      author_id: "member-anna",
      revision: 2,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true
    })

    command(:revise_opportunity_view, %{
      expected_revision: 2,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: false,
      definition_available: true
    })

    expect(:opportunity_view_revised, %{
      author_id: "member-anna",
      revision: 3,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: false
    })
  end

  scenario "sharing a view does not let a colleague revise it",
    actor: :member,
    as: "member-ben" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: true
    })

    command(:revise_opportunity_view, %{
      expected_revision: 1,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true,
      definition_available: true
    })

    rejected(:opportunity_view_author_only)
  end

  scenario "a new submission of an applied edit at the old revision is stale",
    actor: :member,
    as: "member-anna" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false
    })

    given(:opportunity_view_revised, %{
      author_id: "member-anna",
      revision: 2,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true
    })

    command(:revise_opportunity_view, %{
      expected_revision: 1,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true,
      definition_available: true
    })

    rejected(:opportunity_view_revision_current)
  end

  scenario "a stale edit cannot replace newer filters or undo sharing",
    actor: :member,
    as: "member-anna" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false
    })

    given(:opportunity_view_revised, %{
      author_id: "member-anna",
      revision: 2,
      definition: ~s|{"stages":["meeting","proposal"]}|,
      shared: true
    })

    command(:revise_opportunity_view, %{
      expected_revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false,
      definition_available: true
    })

    rejected(:opportunity_view_revision_current)
  end

  scenario "a repeated stage makes the filter invalid", actor: :member do
    command(:save_opportunity_view, %{
      definition: ~s|{"stages":["proposal","proposal"]}|,
      shared: false,
      author_id: "member-anna",
      definition_available: true
    })

    rejected(:opportunity_view_definition_safe)
  end

  scenario "a view needs at least one stage", actor: :member do
    command(:save_opportunity_view, %{
      definition: ~s|{"stages":[]}|,
      shared: false,
      author_id: "member-anna",
      definition_available: true
    })

    rejected(:opportunity_view_definition_safe)
  end

  scenario "an unknown stage cannot replace a saved filter", actor: :member, as: "member-anna" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: false
    })

    command(:revise_opportunity_view, %{
      expected_revision: 1,
      definition: ~s|{"stages":["won"]}|,
      shared: false,
      definition_available: true
    })

    rejected(:opportunity_view_definition_safe)
  end

  scenario "a local search cannot become part of a shared view", actor: :member do
    command(:save_opportunity_view, %{
      definition: ~s|{"search":"renewal","stages":["proposal"]}|,
      shared: true,
      author_id: "member-anna",
      definition_available: true
    })

    rejected(:opportunity_view_definition_safe)
  end

  scenario "an unavailable company cannot be saved as a filter", actor: :member do
    command(:save_opportunity_view, %{
      definition:
        ~s|{"company_id":"22222222-2222-4222-8222-222222222222","stages":["meeting","proposal"]}|,
      shared: true,
      author_id: "member-anna",
      definition_available: false
    })

    rejected(:opportunity_view_definition_available)
  end

  scenario "the author cannot share a filter after losing access",
    actor: :member,
    as: "member-anna" do
    given(:opportunity_view_saved, %{
      author_id: "member-anna",
      revision: 1,
      definition:
        ~s|{"company_id":"22222222-2222-4222-8222-222222222222","stages":["meeting","proposal"]}|,
      shared: false
    })

    command(:revise_opportunity_view, %{
      expected_revision: 1,
      definition:
        ~s|{"company_id":"22222222-2222-4222-8222-222222222222","stages":["meeting","proposal"]}|,
      shared: true,
      definition_available: false
    })

    rejected(:opportunity_view_definition_available)
  end

  scenario "without a viewer credential the list discloses no views even when shared" do
    given(:opportunity_view_saved, %{
      opportunity_view_id: "11111111-1111-4111-8111-111111111111",
      author_id: "member-anna",
      revision: 1,
      definition: ~s|{"stages":["proposal"]}|,
      shared: true
    })

    query(:list_opportunity_views, %{page: 1, page_size: 20})
    answers([])
  end

  scenario "a view ID alone gives no snapshot without a viewer credential" do
    query(:resolve_opportunity_view, %{
      opportunity_view_id: "11111111-1111-4111-8111-111111111111"
    })

    answers(nil)
  end
end

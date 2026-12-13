defmodule Crm.Contracts.Opportunities do
  @moduledoc """
  The deals the business may win: Twenty's Opportunity. A member creates one, changes its
  details, moves it through the stages (new, screening, meeting, proposal, customer), gives it an
  owner, and deletes it to the trash, from where it is restored. Twenty has no rule between
  stages, and neither does this contract: an opportunity moves to any stage it is not in.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :pipeline, id: "crm.opportunities"

  consumes(Crm.Contracts.Companies, [:destroyed], as: [destroyed: :company_destroyed])
  consumes(Crm.Contracts.People, [:destroyed], as: [destroyed: :person_destroyed])

  aggregate :opportunity, "Opportunity" do
    identity(:opportunity_id, generated: :uuid)

    lifecycle do
      status(:active, "Active")
      status(:deleted, "In the trash")
      status(:destroyed, "Destroyed for good", final: true)
      initial(:active, on: :created)
      transition(:active, :deleted, :deleted)
      transition(:deleted, :restored, :active)
      transition(:deleted, :destroyed, :destroyed)
    end

    state do
      field(:deletion_event_id, :id, optional: true)
      field(:deleted_at, :timestamp, optional: true)
      field(:stage, :opportunity_stage, default: :new)
    end

    invariant(
      :current_trash_period,
      "Automatic destruction requires the current deletion event and 30 full days in the trash"
    )

    invariant(:only_an_active_opportunity, "An opportunity in the trash is not changed")
    invariant(:only_a_deleted_opportunity, "Only an opportunity in the trash is restored")

    command :create_opportunity, "Create an opportunity",
      by: [:member, :workflow],
      creates: true,
      emits: :created do
      field(:name, :string, optional: true)
      field(:amount, :money, optional: true)
      field(:close_date, :timestamp, optional: true)
      field(:stage, :opportunity_stage, optional: true, label: "New, unless given")
      field(:company_id, {:id, :company}, optional: true)
      field(:point_of_contact_id, {:id, :person}, optional: true)
      field(:owner_id, {:id, :workspace_member}, optional: true)
    end

    command :edit_opportunity, "Change an opportunity's details",
      by: [:member, :workflow],
      emits: :details_changed,
      rejects: :only_an_active_opportunity,
      from: :active,
      or_rejects: :only_an_active_opportunity do
      field(:name, :string, optional: true)
      field(:amount, :money, optional: true)
      field(:close_date, :timestamp, optional: true)
      field(:company_id, {:id, :company}, optional: true)
      field(:point_of_contact_id, {:id, :person}, optional: true)
    end

    command :move_opportunity, "Move an opportunity to a stage",
      by: [:member, :workflow],
      emits: :stage_changed,
      rejects: [:only_an_active_opportunity, :another_stage],
      from: :active,
      or_rejects: :only_an_active_opportunity do
      field(:stage, :opportunity_stage)
      constraint(:another_stage, "An opportunity moves to a stage it is not in")
    end

    command :assign_opportunity_owner, "Give an opportunity an owner, or take it away",
      by: :member,
      emits: :owner_assigned,
      rejects: :only_an_active_opportunity,
      from: :active,
      or_rejects: :only_an_active_opportunity do
      field(:owner_id, {:id, :workspace_member}, optional: true)
    end

    command(:delete_opportunity, "Delete an opportunity to the trash",
      by: [:member, :workflow],
      emits: :deleted,
      rejects: :only_an_active_opportunity,
      from: :active,
      or_rejects: :only_an_active_opportunity
    )

    command(:restore_opportunity, "Restore an opportunity from the trash",
      by: :member,
      emits: :restored,
      rejects: :only_a_deleted_opportunity,
      from: :deleted,
      or_rejects: :only_a_deleted_opportunity
    )

    command :destroy_opportunity, "Destroy an opportunity in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_opportunity, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_opportunity do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :created, "Opportunity created" do
      field(:name, :string, optional: true)
      field(:amount, :money, optional: true)
      field(:close_date, :timestamp, optional: true)
      field(:stage, :opportunity_stage)
      field(:company_id, {:id, :company}, optional: true)
      field(:point_of_contact_id, {:id, :person}, optional: true)
      field(:owner_id, {:id, :workspace_member}, optional: true)
    end

    event :details_changed, "Opportunity details changed" do
      field(:name, :string, optional: true)
      field(:amount, :money, optional: true)
      field(:close_date, :timestamp, optional: true)
      field(:company_id, {:id, :company}, optional: true)
      field(:point_of_contact_id, {:id, :person}, optional: true)
    end

    event :stage_changed, "Opportunity moved to a stage" do
      field(:stage, :opportunity_stage)
      field(:previous_stage, :opportunity_stage)
    end

    event :owner_assigned, "Opportunity owner assigned" do
      field(:owner_id, {:id, :workspace_member}, optional: true)
    end

    event(:deleted, "Opportunity deleted to the trash")
    event(:restored, "Opportunity restored from the trash")
    event(:destroyed, "Opportunity destroyed for good")
  end

  # Delivered with the commands of the records it links to, so a destroyed record leaves no
  # link behind it in the same transaction.
  read_model :opportunities, "Opportunities",
    delivery: :in_transaction,
    projects: [
      :created,
      :details_changed,
      :stage_changed,
      :owner_assigned,
      :deleted,
      :restored,
      :destroyed,
      :company_destroyed,
      :person_destroyed
    ] do
    field(:opportunity_id, {:id, :opportunity})
    field(:name, :string, optional: true)
    field(:amount, :money, optional: true)
    field(:close_date, :timestamp, optional: true)
    field(:stage, :opportunity_stage)
    field(:company_id, {:id, :company}, optional: true)
    field(:point_of_contact_id, {:id, :person}, optional: true)
    field(:owner_id, {:id, :workspace_member}, optional: true)
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  # A separate result shape keeps contacts and deal details out of search responses.
  read_model :opportunity_search_hits, "Opportunity search results", projects: [] do
    field(:kind, {:enum, [:opportunity]})
    field(:id, :id)
    field(:label, :string)
  end

  query :search_opportunities, "Search opportunities by name",
    reads: :opportunity_search_hits,
    by: :member,
    description: """
    Each page requires unrestricted search, list and read access to opportunities.
    Return up to 20 opportunities in any stage with nonblank names, excluding the trash.
    Match literal text in names only using ICU lowercase. Rank exact matches before
    prefixes and other substrings, then by normalized name and ID. Blank terms, terms
    over 128 UTF-8 bytes before or after trimming, and pages outside 1–100 return no
    results without reading opportunities.
    """ do
    param(:term, :string, label: "Text in the opportunity name")

    param(:page, :integer,
      optional: true,
      label: "Page number, starting at 1 and defaulting to 1"
    )
  end

  read_model :person_opportunity_rows, "Opportunities naming a person as point of contact",
    projects: [] do
    field(:opportunity_id, {:id, :opportunity})
    field(:name, :string, optional: true)
    field(:stage, :opportunity_stage)
  end

  query :opportunities_of_person, "Opportunities where this person is the point of contact",
    reads: :person_opportunity_rows,
    by: :member,
    source: "GRO-88 v1",
    description: """
    Require an active, unerased person and unrestricted grants for this query,
    crm.list_people, crm.find_person, crm.list_opportunities and crm.find_opportunity.
    Include only opportunities explicitly naming this person as point of contact.
    A shared company alone never qualifies. Include all stages and exclude the trash.
    Return up to 25 opportunities per page, ordered by name then opportunity ID.
    """ do
    param(:person_id, {:id, :person})
    param(:page, :integer, optional: true, label: "Page number from 1 to 1,000, default 1")
  end

  query :list_opportunities, "Opportunities, by name",
    reads: :opportunities,
    by: [:member, :workflow] do
    param(:stage, :opportunity_stage, optional: true, label: "Only the ones in this stage")
    param(:company_id, {:id, :company}, optional: true, label: "Only this company's")
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  query :find_opportunity, "An opportunity",
    reads: :opportunities,
    by: [:member, :workflow],
    returns: :one do
    param(:opportunity_id, {:id, :opportunity})
  end

  process_manager :empty_trash, "An opportunity's time in the trash" do
    correlate(:opportunity_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)

    timer(:purge, "The end of its time in the trash",
      wait: {30, :day},
      issues: :destroy_opportunity
    )

    ends_on(:destroyed)
  end

  scenario "a member creates an opportunity, new unless said otherwise" do
    command(:create_opportunity, %{
      name: "Airbnb renewal",
      amount: %{amount_micros: 50_000_000_000, currency_code: "USD"},
      company_id: "company-airbnb"
    })

    expect(:created, %{name: "Airbnb renewal", stage: :new})
  end

  scenario "a member changes an opportunity's details" do
    given(:created, %{name: "Airbnb renewal", stage: :new})

    command(:edit_opportunity, %{name: "Airbnb renewal 2027", point_of_contact_id: "person-brian"})

    expect(:details_changed, %{name: "Airbnb renewal 2027", point_of_contact_id: "person-brian"})
  end

  scenario "an opportunity in the trash is not changed" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    given(:deleted)
    command(:edit_opportunity, %{name: "Airbnb renewal 2027"})
    rejected(:only_an_active_opportunity)
  end

  scenario "a member moves an opportunity to the next stage" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    command(:move_opportunity, %{stage: :meeting})
    expect(:stage_changed, %{stage: :meeting, previous_stage: :new})
  end

  scenario "an opportunity does not move to the stage it is in" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    given(:stage_changed, %{stage: :proposal, previous_stage: :new})
    command(:move_opportunity, %{stage: :proposal})
    rejected(:another_stage)
  end

  scenario "a member gives an opportunity an owner" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    command(:assign_opportunity_owner, %{owner_id: "member-tim"})
    expect(:owner_assigned, %{owner_id: "member-tim"})
  end

  scenario "a member deletes an opportunity to the trash" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    command(:delete_opportunity)
    expect(:deleted)
  end

  scenario "a member restores an opportunity from the trash" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    given(:deleted)
    command(:restore_opportunity)
    expect(:restored)
  end

  scenario "an active opportunity is not restored" do
    given(:created, %{name: "Airbnb renewal", stage: :new})
    command(:restore_opportunity)
    rejected(:only_a_deleted_opportunity)
  end

  scenario "the opportunities in a stage" do
    given(:created, %{opportunity_id: "opportunity-1", name: "Airbnb renewal", stage: :new})
    given(:created, %{opportunity_id: "opportunity-2", name: "Stripe pilot", stage: :new})

    given(:stage_changed, %{
      opportunity_id: "opportunity-2",
      stage: :proposal,
      previous_stage: :new
    })

    query(:list_opportunities, %{stage: :proposal})
    answers([%{name: "Stripe pilot", stage: :proposal}])
  end

  scenario "one opportunity" do
    given(:created, %{opportunity_id: "opportunity-1", name: "Airbnb renewal", stage: :new})
    query(:find_opportunity, %{opportunity_id: "opportunity-1"})
    answers(%{name: "Airbnb renewal"})
  end

  scenario "a member destroys an opportunity in the trash for good" do
    actor(:member)
    given(:created, %{name: "Renewal", stage: :new})
    given(:deleted)
    command(:destroy_opportunity)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy an opportunity deleted again" do
    actor(:member)
    given(:created, %{name: "Renewal", stage: :new})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_opportunity)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy an opportunity deleted again" do
    actor(:member)
    given(:created, %{name: "Renewal", stage: :new})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_opportunity, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "an opportunity not in the trash is not destroyed" do
    actor(:member)
    given(:created, %{name: "Renewal", stage: :new})
    command(:destroy_opportunity)
    rejected(:only_a_deleted_opportunity)
  end

  scenario "an opportunity deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{opportunity_id: "opportunity-1"})
    sets(:purge)
  end

  scenario "an opportunity restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{opportunity_id: "opportunity-1"})
    on(:restored, %{opportunity_id: "opportunity-1"})
    cancels(:purge)
  end

  scenario "an opportunity deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{opportunity_id: "opportunity-1"})
    given(:restored, %{opportunity_id: "opportunity-1"})
    on(:deleted, %{opportunity_id: "opportunity-1"})
    sets(:purge)
  end

  scenario "an opportunity left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{opportunity_id: "opportunity-1"})
    on(:purge)
    issues(:destroy_opportunity, %{opportunity_id: "opportunity-1"})
  end

  scenario "an opportunity destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{opportunity_id: "opportunity-1"})
    on(:destroyed, %{opportunity_id: "opportunity-1"})
    ended(true)
  end

  scenario "an opportunity loses a company and a point of contact destroyed for good" do
    given(:created, %{
      opportunity_id: "opportunity-1",
      stage: :new,
      company_id: "company-a",
      point_of_contact_id: "person-1"
    })

    given(:company_destroyed, %{company_id: "company-a"})
    given(:person_destroyed, %{person_id: "person-1"})
    query(:list_opportunities)
    answers([%{opportunity_id: "opportunity-1", company_id: nil, point_of_contact_id: nil}])
  end

  scenario "a workflow's step: create opportunity" do
    actor(:workflow)
    command(:create_opportunity, %{name: "Renewal"})
    expect(:created)
  end

  scenario "a workflow's step: edit opportunity" do
    actor(:workflow)
    given(:created, %{name: "Renewal", stage: :new})
    command(:edit_opportunity, %{name: "Renewal 2027"})
    expect(:details_changed)
  end

  scenario "a workflow's step: move opportunity" do
    actor(:workflow)
    given(:created, %{name: "Renewal", stage: :new})
    command(:move_opportunity, %{stage: :meeting})
    expect(:stage_changed)
  end

  scenario "a workflow's step: delete opportunity" do
    actor(:workflow)
    given(:created, %{name: "Renewal", stage: :new})
    command(:delete_opportunity)
    expect(:deleted)
  end
end

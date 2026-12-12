defmodule Crm.Contracts.Timeline do
  @moduledoc """
  What happened to a record, newest first, and who did it: Twenty's TimelineActivity. It decides
  nothing. Its read model takes the events of the other contracts, after they are committed, and
  writes one activity on each record an event is about: a company's, a person's or an
  opportunity's own changes, a note's, a task's, an email thread's or a meeting's link to it, an
  email or a meeting with one of its people. Who acted is the event's actor, so the timeline needs
  no `createdBy` of its own. Members see communication activity only while the source is
  visible on this record. Workflow history retains all activities.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :activities, id: "crm.timeline"

  consumes(
    Crm.Contracts.Companies,
    [:added, :details_changed, :account_owner_assigned, :deleted, :restored, :destroyed],
    as: [
      added: :company_added,
      details_changed: :company_details_changed,
      account_owner_assigned: :company_account_owner_assigned,
      deleted: :company_deleted,
      restored: :company_restored,
      destroyed: :company_destroyed
    ]
  )

  consumes(
    Crm.Contracts.People,
    [:added, :details_changed, :company_changed, :deleted, :restored, :destroyed],
    as: [
      added: :person_added,
      details_changed: :person_details_changed,
      company_changed: :person_company_changed,
      deleted: :person_deleted,
      restored: :person_restored,
      destroyed: :person_destroyed
    ]
  )

  consumes(
    Crm.Contracts.Opportunities,
    [
      :created,
      :details_changed,
      :stage_changed,
      :owner_assigned,
      :deleted,
      :restored,
      :destroyed
    ],
    as: [
      created: :opportunity_created,
      details_changed: :opportunity_details_changed,
      stage_changed: :opportunity_stage_changed,
      owner_assigned: :opportunity_owner_assigned,
      deleted: :opportunity_deleted,
      restored: :opportunity_restored,
      destroyed: :opportunity_destroyed
    ]
  )

  consumes(
    Crm.Contracts.Notes,
    [:created, :edited, :linked, :unlinked, :deleted, :restored, :destroyed],
    as: [
      created: :note_created,
      edited: :note_edited,
      linked: :note_linked,
      unlinked: :note_unlinked,
      deleted: :note_deleted,
      restored: :note_restored,
      destroyed: :note_destroyed
    ]
  )

  consumes(
    Crm.Contracts.Tasks,
    [
      :created,
      :edited,
      :status_changed,
      :assigned,
      :linked,
      :unlinked,
      :deleted,
      :restored,
      :destroyed
    ],
    as: [
      created: :task_created,
      edited: :task_edited,
      status_changed: :task_status_changed,
      assigned: :task_assigned,
      linked: :task_linked,
      unlinked: :task_unlinked,
      deleted: :task_deleted,
      restored: :task_restored,
      destroyed: :task_destroyed
    ]
  )

  consumes(
    Crm.Contracts.Dashboards,
    [:created, :edited, :deleted, :restored, :destroyed],
    as: [
      created: :dashboard_created,
      edited: :dashboard_edited,
      deleted: :dashboard_deleted,
      restored: :dashboard_restored,
      destroyed: :dashboard_destroyed
    ]
  )

  consumes(Crm.Contracts.Messages, [:email_imported, :linked, :unlinked],
    as: [linked: :thread_linked, unlinked: :thread_unlinked]
  )

  consumes(Crm.Contracts.Calendar, [:meeting_imported, :linked, :unlinked],
    as: [linked: :meeting_linked, unlinked: :meeting_unlinked]
  )

  read_model :activities, "Timeline activities",
    delivery: :at_least_once,
    projects: [
      :company_added,
      :company_details_changed,
      :company_account_owner_assigned,
      :company_deleted,
      :company_restored,
      :company_destroyed,
      :person_added,
      :person_details_changed,
      :person_company_changed,
      :person_deleted,
      :person_restored,
      :person_destroyed,
      :opportunity_created,
      :opportunity_details_changed,
      :opportunity_stage_changed,
      :opportunity_owner_assigned,
      :opportunity_deleted,
      :opportunity_restored,
      :opportunity_destroyed,
      :note_created,
      :note_edited,
      :note_linked,
      :note_unlinked,
      :note_deleted,
      :note_restored,
      :note_destroyed,
      :task_created,
      :task_edited,
      :task_status_changed,
      :task_assigned,
      :task_linked,
      :task_unlinked,
      :task_deleted,
      :task_restored,
      :task_destroyed,
      :dashboard_created,
      :dashboard_edited,
      :dashboard_deleted,
      :dashboard_restored,
      :dashboard_destroyed,
      :email_imported,
      :thread_linked,
      :thread_unlinked,
      :meeting_imported,
      :meeting_linked,
      :meeting_unlinked
    ] do
    field(:activity_id, :id)
    field(:record_id, :id, label: "The record it happened to")
    field(:name, :string, label: "What happened, as <object>.<event>")
    field(:happened_at, :timestamp)
    field(:workspace_member_id, {:id, :workspace_member}, optional: true, label: "Who did it")

    field(:linked_record_id, :id,
      optional: true,
      label: "The note, task, thread or meeting it names"
    )
  end

  query :timeline, "Visible activity on a record, newest first",
    reads: :activities,
    by: :member do
    param(:record_id, :id,
      label: "A company, a person, an opportunity, a note, a task or a dashboard"
    )
  end

  scenario "a company's timeline: added, then a note linked to it" do
    given(:company_added, %{company_id: "company-airbnb", name: "Airbnb"},
      at: "2026-10-01T09:00:00Z"
    )

    given(:note_linked, %{note_id: "note-1", company_id: "company-airbnb"},
      at: "2026-10-02T09:00:00Z"
    )

    query(:timeline, %{record_id: "company-airbnb"})

    answers([
      %{name: "note.linked", linked_record_id: "note-1"},
      %{name: "company.added"}
    ])
  end
end

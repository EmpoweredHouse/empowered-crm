defmodule Crm.Timeline.Activities do
  @moduledoc """
  The read model `activities`: one row per record an event is about, named `<object>.<event>`
  (`company.added`, `note.linked`), with who did it and, for a link, the note, task, thread or
  meeting it names. Delivered after the commit, so a replay writes each row once: its id is the
  event's and the record's.
  """

  use Crm.Contracts.Timeline, read_model: :activities

  alias Crm.{Links, ReadModels}

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Timeline,
      read_model: :activities,
      table: "timeline_activities",
      key: :activity_id,
      columns: &%{record_id: &1.record_id, happened_at: &1.happened_at}
    }

  @impl true
  def company_added(event), do: on(event, event.company_id, "company.added")
  @impl true
  def company_details_changed(event), do: on(event, event.company_id, "company.details_changed")
  @impl true
  def company_account_owner_assigned(event),
    do: on(event, event.company_id, "company.account_owner_assigned")

  @impl true
  def company_deleted(event), do: on(event, event.company_id, "company.deleted")
  @impl true
  def company_restored(event), do: on(event, event.company_id, "company.restored")
  @impl true
  def company_destroyed(event), do: on(event, event.company_id, "company.destroyed")
  @impl true
  def person_added(event), do: on(event, event.person_id, "person.added")
  @impl true
  def person_details_changed(event), do: on(event, event.person_id, "person.details_changed")
  @impl true
  def person_company_changed(event), do: on(event, event.person_id, "person.company_changed")
  @impl true
  def person_deleted(event), do: on(event, event.person_id, "person.deleted")
  @impl true
  def person_restored(event), do: on(event, event.person_id, "person.restored")
  @impl true
  def person_destroyed(event), do: on(event, event.person_id, "person.destroyed")
  @impl true
  def opportunity_created(event), do: on(event, event.opportunity_id, "opportunity.created")
  @impl true
  def opportunity_details_changed(event),
    do: on(event, event.opportunity_id, "opportunity.details_changed")

  @impl true
  def opportunity_stage_changed(event),
    do: on(event, event.opportunity_id, "opportunity.stage_changed")

  @impl true
  def opportunity_owner_assigned(event),
    do: on(event, event.opportunity_id, "opportunity.owner_assigned")

  @impl true
  def opportunity_deleted(event), do: on(event, event.opportunity_id, "opportunity.deleted")
  @impl true
  def opportunity_restored(event), do: on(event, event.opportunity_id, "opportunity.restored")
  @impl true
  def opportunity_destroyed(event), do: on(event, event.opportunity_id, "opportunity.destroyed")
  @impl true
  def note_created(event), do: on(event, event.note_id, "note.created")
  @impl true
  def note_edited(event), do: on(event, event.note_id, "note.edited")
  @impl true
  def note_deleted(event), do: on(event, event.note_id, "note.deleted")
  @impl true
  def note_restored(event), do: on(event, event.note_id, "note.restored")
  @impl true
  def note_destroyed(event), do: on(event, event.note_id, "note.destroyed")
  @impl true
  def dashboard_created(event), do: on(event, event.dashboard_id, "dashboard.created")
  @impl true
  def dashboard_edited(event), do: on(event, event.dashboard_id, "dashboard.edited")
  @impl true
  def dashboard_deleted(event), do: on(event, event.dashboard_id, "dashboard.deleted")
  @impl true
  def dashboard_restored(event), do: on(event, event.dashboard_id, "dashboard.restored")
  @impl true
  def dashboard_destroyed(event), do: on(event, event.dashboard_id, "dashboard.destroyed")
  @impl true
  def task_created(event), do: on(event, event.task_id, "task.created")
  @impl true
  def task_edited(event), do: on(event, event.task_id, "task.edited")
  @impl true
  def task_status_changed(event), do: on(event, event.task_id, "task.status_changed")
  @impl true
  def task_assigned(event), do: on(event, event.task_id, "task.assigned")
  @impl true
  def task_deleted(event), do: on(event, event.task_id, "task.deleted")
  @impl true
  def task_restored(event), do: on(event, event.task_id, "task.restored")
  @impl true
  def task_destroyed(event), do: on(event, event.task_id, "task.destroyed")
  @impl true
  def note_linked(event), do: on_linked(event, event.note_id, "note.linked")
  @impl true
  def note_unlinked(event), do: on_linked(event, event.note_id, "note.unlinked")
  @impl true
  def task_linked(event), do: on_linked(event, event.task_id, "task.linked")
  @impl true
  def task_unlinked(event), do: on_linked(event, event.task_id, "task.unlinked")
  @impl true
  def thread_linked(event), do: on_linked(event, event.message_thread_id, "thread.linked")
  @impl true
  def thread_unlinked(event), do: on_linked(event, event.message_thread_id, "thread.unlinked")
  @impl true
  def meeting_linked(event), do: on_linked(event, event.calendar_event_id, "meeting.linked")
  @impl true
  def meeting_unlinked(event), do: on_linked(event, event.calendar_event_id, "meeting.unlinked")

  @impl true
  def email_imported(event) do
    for person <- people(event.participants),
        do: write(event, person, "email.imported", event.received_at, event.message_id)

    :ok
  end

  @impl true
  def meeting_imported(event) do
    for person <- people(event.participants),
        do:
          write(
            event,
            person,
            "meeting.imported",
            event.starts_at || ReadModels.at(event),
            event.calendar_event_id
          )

    :ok
  end

  # The events it takes carry people's and correspondents' details, and its rows keep none of
  # them: an activity names a record and an event, never what the event said.
  @impl true
  def forget(_subject, _id), do: :ok

  @impl true
  def reset, do: ReadModels.reset(table())

  defp on(event, record, name), do: write(event, record, name, ReadModels.at(event), nil)

  # A link's activity is on the record it links to, and names what was linked.
  defp on_linked(event, linked, name) do
    {:ok, key} = Links.key(event)
    [_kind, record] = String.split(key, ":", parts: 2)
    write(event, record, name, ReadModels.at(event), linked)
  end

  defp write(event, record, name, at, linked) do
    ReadModels.put(table(), %{
      activity_id: "#{event.__meta__.id}:#{record}",
      record_id: record,
      name: name,
      happened_at: at,
      workspace_member_id: ReadModels.member(event),
      linked_record_id: linked
    })
  end

  defp people(participants),
    do:
      participants |> Enum.map(&Map.get(&1, :person_id)) |> Enum.reject(&is_nil/1) |> Enum.uniq()
end

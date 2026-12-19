defmodule Crm.Contracts.Tasks do
  @moduledoc """
  What members have to do: Twenty's Task, and its TaskTarget as links. A member creates a task,
  changes it, moves it between to do, in progress and done, gives it to an assignee, links it to
  the companies, people and opportunities it is about, and deletes it to the trash, from where it
  is restored. A link names exactly one record, and a task is linked to a record once.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :activities, id: "crm.tasks"

  consumes(Crm.Contracts.Companies, [:destroyed], as: [destroyed: :company_destroyed])
  consumes(Crm.Contracts.People, [:destroyed], as: [destroyed: :person_destroyed])
  consumes(Crm.Contracts.Opportunities, [:destroyed], as: [destroyed: :opportunity_destroyed])

  aggregate :task, "Task" do
    identity(:task_id, generated: :uuid)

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
      field(:progress, :task_status, optional: true)
      field(:status_event_id, :id, optional: true)
      field(:last_open_status, :task_status, optional: true)
      field(:links, {:list, :string}, default: [])
    end

    invariant(
      :current_trash_period,
      "Automatic destruction requires the current deletion event and 30 full days in the trash"
    )

    invariant(:only_an_active_task, "A task in the trash is not changed")
    invariant(:only_a_deleted_task, "Only a task in the trash is restored")
    invariant(:linked_once, "A task is linked to a record once")
    invariant(:only_a_linked_record, "A task is unlinked only from a record it is linked to")

    invariant(
      :valid_task_deadline,
      "A deadline kind requires a timestamp and a calendar day uses exactly midnight UTC"
    )

    invariant(
      :reopen_to_prior_status,
      "Reopen to the last open status, or To Do if the task was created Done and has never been open"
    )

    invariant(
      :current_task_status,
      "The task status has changed. Review the current status and try again."
    )

    command :create_task, "Create a task",
      by: [:member, :workflow],
      creates: true,
      emits: :created,
      rejects: :valid_task_deadline do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:due_at, :timestamp, optional: true)
      field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)
      field(:status, :task_status, optional: true, label: "To do, unless given")
      field(:assignee_id, {:id, :workspace_member}, optional: true)
    end

    command :edit_task, "Change a task",
      by: [:member, :workflow],
      emits: :edited,
      rejects: [:only_an_active_task, :valid_task_deadline],
      from: :active,
      or_rejects: :only_an_active_task do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:due_at, :timestamp, optional: true)
      field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)
    end

    command :change_task_status, "Move a task to to do, in progress or done",
      by: [:member, :workflow],
      emits: :status_changed,
      rejects: [
        :only_an_active_task,
        :another_status,
        :reopen_to_prior_status,
        :current_task_status
      ],
      from: :active,
      or_rejects: :only_an_active_task do
      field(:status, :task_status)
      field(:expected_status_event_id, :id, optional: true)
      constraint(:another_status, "A task moves to a status it is not in")
    end

    command :assign_task, "Give a task to a member, or take it back",
      by: [:member, :workflow],
      emits: :assigned,
      rejects: :only_an_active_task,
      from: :active,
      or_rejects: :only_an_active_task do
      field(:assignee_id, {:id, :workspace_member}, optional: true)
    end

    command :link_task, "Link a task to a record",
      by: [:member, :workflow],
      emits: :linked,
      rejects: [:only_an_active_task, :linked_once, :one_record],
      from: :active,
      or_rejects: :only_an_active_task do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    command :unlink_task, "Unlink a task from a record",
      by: :member,
      emits: :unlinked,
      rejects: [:only_an_active_task, :only_a_linked_record, :one_record],
      from: :active,
      or_rejects: :only_an_active_task do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    command(:delete_task, "Delete a task to the trash",
      by: [:member, :workflow],
      emits: :deleted,
      rejects: :only_an_active_task,
      from: :active,
      or_rejects: :only_an_active_task
    )

    command(:restore_task, "Restore a task from the trash",
      by: :member,
      emits: :restored,
      rejects: :only_a_deleted_task,
      from: :deleted,
      or_rejects: :only_a_deleted_task
    )

    command :destroy_task, "Destroy a task in the trash for good",
      by: :member,
      emits: :destroyed,
      rejects: [:only_a_deleted_task, :current_trash_period],
      from: :deleted,
      or_rejects: :only_a_deleted_task do
      field(:expected_deletion_id, :id, optional: true, supplied_by: :host)
    end

    event :created, "Task created" do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:due_at, :timestamp, optional: true)
      field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)
      field(:status, :task_status)
      field(:assignee_id, {:id, :workspace_member}, optional: true)
    end

    event :edited, "Task changed" do
      field(:title, :string, optional: true)
      field(:body, :rich_text, optional: true)
      field(:due_at, :timestamp, optional: true)
      field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)
    end

    event :status_changed, "Task moved to a status" do
      field(:status, :task_status)
    end

    event :assigned, "Task given to a member" do
      field(:assignee_id, {:id, :workspace_member}, optional: true)
    end

    event :linked, "Task linked to a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    event :unlinked, "Task unlinked from a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    event(:deleted, "Task deleted to the trash")
    event(:restored, "Task restored from the trash")
    event(:destroyed, "Task destroyed for good")
  end

  # Delivered with the commands of the records it links to, so a destroyed record leaves no
  # link behind it in the same transaction.
  read_model :tasks, "Tasks",
    delivery: :in_transaction,
    projects: [
      :created,
      :edited,
      :status_changed,
      :assigned,
      :linked,
      :unlinked,
      :deleted,
      :restored,
      :destroyed,
      :company_destroyed,
      :person_destroyed,
      :opportunity_destroyed
    ] do
    field(:task_id, {:id, :task})
    field(:title, :string, optional: true)
    field(:body, :rich_text, optional: true)
    field(:due_at, :timestamp, optional: true)
    field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)
    field(:status, :task_status)
    field(:assignee_id, {:id, :workspace_member}, optional: true)
    field(:company_ids, {:list, :id}, label: "The companies it is linked to")
    field(:person_ids, {:list, :id}, label: "The people it is linked to")
    field(:opportunity_ids, {:list, :id}, label: "The opportunities it is linked to")
    field(:added_at, :timestamp)
    field(:changed_at, :timestamp)
    field(:deleted_at, :timestamp, optional: true)
  end

  # A separate result shape keeps task bodies and links out of search responses.
  read_model :task_search_hits, "Task search results", projects: [] do
    field(:kind, {:enum, [:task]})
    field(:id, :id)
    field(:label, :string)
  end

  query :search_tasks, "Search tasks by title",
    reads: :task_search_hits,
    by: :member,
    description: """
    Each page requires unrestricted search, list and read access to tasks.
    Return up to 20 tasks in any status with nonblank titles, excluding the trash.
    Match literal text in titles only using ICU lowercase. Rank exact matches before
    prefixes and other substrings, then by normalized title and ID. Blank terms, terms
    over 128 UTF-8 bytes before or after trimming, and pages outside 1–100 return no
    results without reading tasks.
    """ do
    param(:term, :string, label: "Text in the task title")

    param(:page, :integer,
      optional: true,
      label: "Page number, starting at 1 and defaulting to 1"
    )
  end

  read_model :task_page, "Task page and full counts", projects: [] do
    field(:as_of, :timestamp, label: "One server instant for all Europe/Warsaw deadline groups")
    field(:page, :integer)
    field(:page_size, :integer, label: "Shared limit across readable and restricted items")

    field(:total, :integer,
      label: "Full selected count. Sum each breakdown separately and add restricted_count to each"
    )

    field(:items, {:list, :task_page_item}, label: "Readable tasks on this page")

    field(:restricted_items, {:list, :restricted_task_page_item},
      label:
        "Show only Restricted task, deadline and authorized Contact owner. No links, task actions or sorting by hidden data"
    )

    field(:restricted_count, :integer,
      label:
        "Full restricted section in the selected view, outside all due groups and status columns"
    )

    field(:all_count, :integer, label: "All readable active tasks, including completed tasks")
    field(:mine_count, :integer, label: "Assigned to the viewer, including completed tasks")

    field(:unassigned_count, :integer,
      label: "Readable tasks with no assignee, including completed tasks"
    )

    field(:overdue_count, :integer, label: "Unfinished and late")
    field(:done_count, :integer, label: "Completed readable tasks")

    field(:due_overdue_count, :integer)
    field(:due_today_count, :integer)
    field(:due_next_seven_days_count, :integer)
    field(:due_later_count, :integer)
    field(:due_undated_count, :integer, label: "No due date")
    field(:due_done_count, :integer, label: "Done takes precedence over any deadline")
    field(:status_todo_count, :integer)
    field(:status_in_progress_count, :integer)
    field(:status_done_count, :integer)
  end

  query :page_tasks, "Page tasks with matching list and board counts",
    reads: :task_page,
    by: :member,
    returns: :one,
    source: "GRO-84 v1",
    description: """
    Recheck direct unrestricted page_tasks, list_tasks and find_task grants and access
    to every linked record on each request. No delegation or admin bypass. Validate inputs
    before reading. If verification fails, return no page or counts and allow retry.
    Use one authorized snapshot for rows and totals.
    Filter by search and status before counting each task once per overlapping tab.
    Group and sort the selected view before paging. Return full totals even on empty pages.
    """ do
    param(:view, {:enum, [:all, :mine, :unassigned, :overdue, :done]},
      optional: true,
      label: "Default All. Existing Mine links select the signed-in member's tasks"
    )

    param(:status, :task_status, optional: true, label: "Readable tasks in this status only")

    param(:q, :string,
      optional: true,
      label:
        "Literal case-insensitive search of readable titles and bodies, up to 128 UTF-8 bytes"
    )

    param(:sort, {:enum, [:title, :status, :due, :assignee]},
      optional: true,
      label: "Default effective deadline, undated last. Break readable ties by task ID"
    )

    param(:dir, {:enum, [:asc, :desc]}, optional: true, label: "Direction, default ascending")
    param(:page, :integer, optional: true, label: "Page number from 1 to 1,000, default 1")
    param(:page_size, :integer, optional: true, label: "Rows per page from 1 to 100, default 25")

    param(:in_trash, :boolean,
      optional: true,
      label: "Default false. Trash is separate from active tab counts"
    )

    constraint(
      :restricted_assignments,
      "Only the assignee sees or counts a confirmed restriction in Mine and, when late, Overdue. Exclude it everywhere else and whenever search or status filters apply."
    )
  end

  query :tasks_of_record, "The tasks of a record, soonest due first",
    reads: :tasks,
    by: :member do
    param(:record_id, :id, label: "A company, a person or an opportunity")
  end

  query :tasks_of_assignee, "A member's tasks, soonest due first", reads: :tasks, by: :member do
    param(:assignee_id, {:id, :workspace_member})
    param(:status, :task_status, optional: true, label: "Only the ones in this status")
  end

  query :list_tasks, "Tasks, soonest due first", reads: :tasks, by: [:member, :workflow] do
    param(:status, :task_status, optional: true, label: "Only the ones in this status")
    param(:in_trash, :boolean, optional: true, label: "The trash instead of the active ones")
  end

  query :find_task, "A task", reads: :tasks, by: [:member, :workflow], returns: :one do
    param(:task_id, {:id, :task})
  end

  process_manager :empty_trash, "A task's time in the trash" do
    correlate(:task_id)

    state do
      field(:deletion_event_id, :id, optional: true)
    end

    starts_on(:deleted, sets: :purge)
    on(:restored, cancels: :purge)
    on(:deleted, sets: :purge)
    timer(:purge, "The end of its time in the trash", wait: {30, :day}, issues: :destroy_task)
    ends_on(:destroyed)
  end

  scenario "a member creates a task, to do unless said otherwise" do
    command(:create_task, %{title: "Send the proposal", assignee_id: "member-tim"})
    expect(:created, %{title: "Send the proposal", status: :todo, assignee_id: "member-tim"})
  end

  scenario "a member changes a task" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:edit_task, %{title: "Send the proposal", due_at: "2026-11-02T09:00:00Z"})
    expect(:edited, %{due_at: "2026-11-02T09:00:00Z"})
  end

  scenario "a member creates a task due on Friday as a calendar day" do
    actor(:member)
    command(:create_task, %{due_at: "2026-12-18T00:00:00Z", due_kind: :calendar_day})
    expect(:created, %{due_at: "2026-12-18T00:00:00Z", due_kind: :calendar_day})
  end

  scenario "a member cannot create a task with noon UTC as a calendar day" do
    actor(:member)
    command(:create_task, %{due_at: "2026-12-18T12:00:00Z", due_kind: :calendar_day})
    rejected(:valid_task_deadline)
  end

  scenario "a member changes Friday's deadline to exactly 14:30 in Warsaw" do
    actor(:member)
    given(:created, %{status: :todo, due_at: "2026-12-18T00:00:00Z", due_kind: :calendar_day})
    command(:edit_task, %{due_at: "2026-12-18T13:30:00Z", due_kind: :instant})
    expect(:edited, %{due_at: "2026-12-18T13:30:00Z", due_kind: :instant})
  end

  scenario "a member cannot edit a task to use noon UTC as a calendar day" do
    actor(:member)
    given(:created, %{status: :todo, due_at: "2026-12-18T00:00:00Z", due_kind: :calendar_day})
    command(:edit_task, %{due_at: "2026-12-18T12:00:00Z", due_kind: :calendar_day})
    rejected(:valid_task_deadline)
  end

  scenario "a task in the trash is not changed" do
    given(:created, %{title: "Send the proposal", status: :todo})
    given(:deleted)
    command(:edit_task, %{title: "Send it"})
    rejected(:only_an_active_task)
  end

  scenario "a member marks a task done" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:change_task_status, %{status: :done})
    expect(:status_changed, %{status: :done})
  end

  scenario "a task does not move to the status it is in" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:change_task_status, %{status: :todo})
    rejected(:another_status)
  end

  scenario "a completed task returns to In Progress when that was its last open status" do
    given(:created, %{status: :in_progress})
    given(:status_changed, %{status: :done})
    command(:change_task_status, %{status: :in_progress})
    expect(:status_changed, %{status: :in_progress})
  end

  scenario "a task completed from In Progress cannot reopen to To Do" do
    given(:created, %{status: :in_progress})
    given(:status_changed, %{status: :done})
    command(:change_task_status, %{status: :todo})
    rejected(:reopen_to_prior_status)
  end

  scenario "an earlier completion cannot reopen a task after another reopen and completion" do
    given(:created, %{status: :in_progress})
    given(:status_changed, %{status: :done})
    given(:status_changed, %{status: :in_progress})
    given(:status_changed, %{status: :done})
    command(:change_task_status, %{status: :in_progress, expected_status_event_id: "old"})
    rejected(:current_task_status)
  end

  scenario "a member gives a task to another member" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:assign_task, %{assignee_id: "member-ana"})
    expect(:assigned, %{assignee_id: "member-ana"})
  end

  scenario "a member links a task to an opportunity" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:link_task, %{opportunity_id: "opportunity-1"})
    expect(:linked, %{opportunity_id: "opportunity-1"})
  end

  scenario "a task is not linked to a record twice" do
    given(:created, %{title: "Send the proposal", status: :todo})
    given(:linked, %{opportunity_id: "opportunity-1"})
    command(:link_task, %{opportunity_id: "opportunity-1"})
    rejected(:linked_once)
  end

  scenario "a task's link names one record" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:link_task, %{})
    rejected(:one_record)
  end

  scenario "a member unlinks a task from an opportunity" do
    given(:created, %{title: "Send the proposal", status: :todo})
    given(:linked, %{opportunity_id: "opportunity-1"})
    command(:unlink_task, %{opportunity_id: "opportunity-1"})
    expect(:unlinked, %{opportunity_id: "opportunity-1"})
  end

  scenario "a task is not unlinked from a record it is not linked to" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:unlink_task, %{company_id: "company-airbnb"})
    rejected(:only_a_linked_record)
  end

  scenario "a task's unlink names one record" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:unlink_task, %{company_id: "company-airbnb", person_id: "person-brian"})
    rejected(:one_record)
  end

  scenario "a member deletes a task to the trash" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:delete_task)
    expect(:deleted)
  end

  scenario "a member restores a task from the trash" do
    given(:created, %{title: "Send the proposal", status: :todo})
    given(:deleted)
    command(:restore_task)
    expect(:restored)
  end

  scenario "an active task is not restored" do
    given(:created, %{title: "Send the proposal", status: :todo})
    command(:restore_task)
    rejected(:only_a_deleted_task)
  end

  scenario "the tasks of a person" do
    given(:created, %{task_id: "task-1", title: "Call Brian", status: :todo})
    given(:linked, %{task_id: "task-1", person_id: "person-brian"})
    given(:created, %{task_id: "task-2", title: "Call Patrick", status: :todo})
    given(:linked, %{task_id: "task-2", person_id: "person-patrick"})
    query(:tasks_of_record, %{record_id: "person-brian"})
    answers([%{task_id: "task-1"}])
  end

  scenario "a member's open tasks" do
    given(:created, %{task_id: "task-1", title: "Call", status: :todo, assignee_id: "member-tim"})
    given(:created, %{task_id: "task-2", title: "Mail", status: :todo, assignee_id: "member-tim"})
    given(:status_changed, %{task_id: "task-2", status: :done})
    query(:tasks_of_assignee, %{assignee_id: "member-tim", status: :todo})
    answers([%{task_id: "task-1"}])
  end

  scenario "every task to do, and not those done or in the trash" do
    given(:created, %{task_id: "task-1", title: "Call", status: :todo})
    given(:created, %{task_id: "task-2", title: "Mail", status: :todo})
    given(:status_changed, %{task_id: "task-2", status: :done})
    given(:created, %{task_id: "task-3", title: "Old", status: :todo})
    given(:deleted, %{task_id: "task-3"})
    query(:list_tasks, %{status: :todo})
    answers([%{task_id: "task-1"}])
  end

  scenario "one task" do
    given(:created, %{task_id: "task-1", title: "Call Brian", status: :todo})
    query(:find_task, %{task_id: "task-1"})
    answers(%{title: "Call Brian"})
  end

  scenario "a member destroys a task in the trash for good" do
    actor(:member)
    given(:created, %{title: "Call Brian", status: :todo})
    given(:deleted)
    command(:destroy_task)
    expect(:destroyed)
  end

  scenario "a member can immediately destroy a task deleted again" do
    actor(:member)
    given(:created, %{title: "Call Brian", status: :todo})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_task)
    expect(:destroyed)
  end

  scenario "an earlier purge cannot destroy a task deleted again" do
    actor(:member)
    given(:created, %{title: "Call Brian", status: :todo})
    given(:deleted)
    given(:restored)
    given(:deleted)
    command(:destroy_task, %{expected_deletion_id: "earlier-deletion"})
    rejected(:current_trash_period)
  end

  scenario "a task not in the trash is not destroyed" do
    actor(:member)
    given(:created, %{title: "Call Brian", status: :todo})
    command(:destroy_task)
    rejected(:only_a_deleted_task)
  end

  scenario "a task deleted to the trash waits there to be destroyed" do
    target(:empty_trash)
    on(:deleted, %{task_id: "task-1"})
    sets(:purge)
  end

  scenario "a task restored from the trash is not destroyed" do
    target(:empty_trash)
    given(:deleted, %{task_id: "task-1"})
    on(:restored, %{task_id: "task-1"})
    cancels(:purge)
  end

  scenario "a task deleted again waits in the trash again" do
    target(:empty_trash)
    given(:deleted, %{task_id: "task-1"})
    given(:restored, %{task_id: "task-1"})
    on(:deleted, %{task_id: "task-1"})
    sets(:purge)
  end

  scenario "a task left in the trash is destroyed" do
    target(:empty_trash)
    given(:deleted, %{task_id: "task-1"})
    on(:purge)
    issues(:destroy_task, %{task_id: "task-1"})
  end

  scenario "a task destroyed is no longer watched" do
    target(:empty_trash)
    given(:deleted, %{task_id: "task-1"})
    on(:destroyed, %{task_id: "task-1"})
    ended(true)
  end

  scenario "a record destroyed for good has no tasks left" do
    given(:created, %{task_id: "task-1", title: "Call Brian", status: :todo})
    given(:linked, %{task_id: "task-1", person_id: "person-brian"})
    given(:person_destroyed, %{person_id: "person-brian"})
    query(:tasks_of_record, %{record_id: "person-brian"})
    answers([])
  end

  scenario "a workflow's step: create task" do
    actor(:workflow)
    command(:create_task, %{title: "Call Brian"})
    expect(:created)
  end

  scenario "a workflow's step: edit task" do
    actor(:workflow)
    given(:created, %{title: "Call", status: :todo})
    command(:edit_task, %{title: "Call Brian"})
    expect(:edited)
  end

  scenario "a workflow's step: change task status" do
    actor(:workflow)
    given(:created, %{title: "Call", status: :todo})
    command(:change_task_status, %{status: :done})
    expect(:status_changed)
  end

  scenario "a workflow's step: assign task" do
    actor(:workflow)
    given(:created, %{title: "Call", status: :todo})
    command(:assign_task, %{assignee_id: "member-tim"})
    expect(:assigned)
  end

  scenario "a workflow's step: delete task" do
    actor(:workflow)
    given(:created, %{title: "Call", status: :todo})
    command(:delete_task)
    expect(:deleted)
  end

  scenario "a workflow's step: link task" do
    actor(:workflow)
    given(:created, %{title: "Call", status: :todo})
    command(:link_task, %{person_id: "person-1"})
    expect(:linked)
  end
end

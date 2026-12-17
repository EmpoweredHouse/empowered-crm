defmodule CrmWeb.Live.RecordTabs do
  @moduledoc """
  The tabs of a company's, a person's and an opportunity's page: its timeline, notes, tasks,
  emails, meetings and files, as Twenty's record page shows them. A record page calls `mount/3` with
  what the record is, renders `tabs/1`, and the events of the tabs are handled here, through a
  hook on the page's `handle_event`.

  A note or a task written here is two commands: it is created, then linked to the record. Each
  goes through `CrmWeb.ContractCall`, so a person without `crm.link_note` writes no note here.
  """

  use CrmWeb, :html

  import Phoenix.LiveView,
    only: [attach_hook: 4, put_flash: 3, get_connect_params: 1, push_event: 3]

  alias CrmWeb.{ContractCall, RecordSubmission}
  alias CrmWeb.Live.{Files, RecordPanel, Records}

  @tabs [
    {"timeline", "Timeline", "crm.timeline"},
    {"notes", "Notes", "crm.notes_of_record"},
    {"tasks", "Tasks", "crm.tasks_of_record"},
    {"emails", "Emails", "crm.emails_of_record"},
    {"meetings", "Meetings", "crm.meetings_of_record"},
    {"files", "Files", "crm.attachments_of_record"}
  ]

  @queries Map.new(@tabs, fn {key, _, query} -> {key, query} end)

  @objects %{
    "company" => Crm.Contracts.Companies,
    "person" => Crm.Contracts.People,
    "opportunity" => Crm.Contracts.Opportunities,
    "note" => Crm.Contracts.Notes,
    "task" => Crm.Contracts.Tasks,
    "email" => Crm.Contracts.Messages,
    "thread" => Crm.Contracts.Messages,
    "meeting" => Crm.Contracts.Calendar,
    "dashboard" => Crm.Contracts.Dashboards
  }

  @doc "Sets the tabs up on a record page: `kind` is `:company`, `:person` or `:opportunity`."
  @spec mount(Phoenix.LiveView.Socket.t(), atom(), String.t()) :: Phoenix.LiveView.Socket.t()
  def mount(socket, kind, record_id) do
    tabs = visible_tabs(socket.assigns.actor, MapSet.new())
    record = %{kind: kind, id: record_id}
    params = get_connect_params(socket)
    task = RecordSubmission.open(socket.assigns.actor, :task, record, params["task_submission"])
    note = RecordSubmission.open(socket.assigns.actor, :note, record, params["note_submission"])

    # LiveView can recover the fields of the form that was visible at disconnect.
    pending = [{"notes", note}, {"tasks", task}]
    ordered = if params["active_submission"] == "task", do: Enum.reverse(pending), else: pending

    tab =
      Enum.find_value(ordered, fn {key, submission} ->
        if submission.recovered? and List.keymember?(tabs, key, 0), do: key
      end) || List.first(tabs, {nil, nil, nil}) |> elem(0)

    socket
    |> assign(:tab_record, record)
    |> CrmWeb.Live.ValuePanel.mount()
    |> assign(:denied_queries, MapSet.new())
    |> assign(:tab, tab)
    |> assign_form(:note, note)
    |> assign_form(:task, task)
    |> assign(:files_title, "Files")
    |> attach_hook(:record_tabs, :handle_event, &handle_event/3)
    |> Files.setup(:"#{kind}_id", record_id)
    |> load()
  end

  @doc "Reads the open tab's rows again."
  @spec load(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def load(socket), do: socket |> read_tab() |> select_readable()

  defp read_tab(%{assigns: %{tab: nil}} = socket),
    do: assign(socket, panel_actor: socket.assigns.actor, panel_result: :denied)

  defp read_tab(%{assigns: %{tab: "files"}} = socket), do: Files.load(socket)

  defp read_tab(%{assigns: %{tab: tab, tab_record: %{id: id}}} = socket),
    do: RecordPanel.load(socket, Map.fetch!(@queries, tab), %{record_id: id})

  defp select_readable(%{assigns: %{tab: nil}} = socket), do: socket

  defp select_readable(%{assigns: %{panel_result: :denied} = assigns} = socket) do
    denied = deny_target(assigns)
    socket = assign(socket, :denied_queries, denied)

    case visible_tabs(assigns.panel_actor, denied) do
      [{key, _, _} | _] -> open_tab(socket, key)
      [] -> assign(socket, :tab, nil)
    end
  end

  defp select_readable(socket), do: socket

  # Meeting attachments and record files share a query but have different targets.
  defp deny_target(%{tab: "files", files_target: {:calendar_event_id, _}} = assigns),
    do: assigns.denied_queries

  defp deny_target(assigns),
    do: MapSet.put(assigns.denied_queries, Map.fetch!(@queries, assigns.tab))

  defp visible_tabs(actor, denied) do
    for {_, _, query} = tab <- @tabs,
        ContractCall.can?(actor, query),
        not MapSet.member?(denied, query),
        do: tab
  end

  @doc false
  def handle_event("retry_panel", _, %{assigns: %{panel_result: :unavailable}} = socket),
    do: {:halt, load(socket)}

  def handle_event("retry_panel", _, socket), do: {:halt, socket}

  def handle_event("tab", %{"tab" => tab}, socket) do
    %{panel_actor: actor, denied_queries: denied} = socket.assigns

    if List.keymember?(visible_tabs(actor, denied), tab, 0),
      do: {:halt, open_tab(socket, tab)},
      else: {:halt, socket}
  end

  def handle_event(
        "meeting_files",
        %{"id" => id},
        %{assigns: %{tab: "meetings", panel_result: {:ok, meetings}}} = socket
      ) do
    %{panel_actor: actor, denied_queries: denied} = socket.assigns

    with true <- List.keymember?(visible_tabs(actor, denied), "files", 0),
         %{files_allowed?: true} <- Enum.find(meetings, &(&1.calendar_event_id == id)) do
      {:halt,
       socket
       |> assign(tab: "files", files_title: "Files")
       |> Files.target(:calendar_event_id, id)
       |> load()}
    else
      _ -> {:halt, socket}
    end
  end

  def handle_event("meeting_files", _, socket), do: {:halt, socket}

  def handle_event(
        event,
        %{"submission" => token} = params,
        %{
          assigns: %{
            tab: "notes",
            panel_result: {:ok, _},
            note_form: %{submission: %{token: token} = submission}
          }
        } = socket
      )
      when event in ~w(add_note change_note retry_note_link) do
    {:halt, form_event(socket, :note, event, submission, params)}
  end

  def handle_event(
        event,
        %{"submission" => token} = params,
        %{
          assigns: %{
            tab: "tasks",
            panel_result: {:ok, _},
            task_form: %{submission: %{token: token} = submission}
          }
        } = socket
      )
      when event in ~w(add_task change_task retry_task_link) do
    {:halt, form_event(socket, :task, event, submission, params)}
  end

  def handle_event(event, _, socket)
      when event in ~w(add_task change_task retry_task_link add_note change_note retry_note_link),
      do: {:halt, socket}

  def handle_event("complete_task", %{"id" => id, "status" => status}, socket) do
    {:halt,
     socket
     |> result(
       ContractCall.command(socket, "crm.change_task_status", %{task_id: id, status: status})
     )
     |> load()}
  end

  def handle_event("unlink", %{"what" => what, "id" => id}, socket) when what in ~w(note task) do
    field = "#{what}_id"
    input = Map.put(record_link(socket), field, id)

    {:halt, socket |> result(ContractCall.command(socket, "crm.unlink_#{what}", input)) |> load()}
  end

  def handle_event(event, params, socket) do
    case Files.handle_event(event, params, socket) do
      {:halt, updated} -> {:halt, select_readable(updated)}
      {:cont, _} = next -> next
    end
  end

  defp open_tab(socket, "files") do
    %{kind: kind, id: id} = socket.assigns.tab_record

    socket
    |> assign(tab: "files", files_title: "Files")
    |> Files.target(:"#{kind}_id", id)
    |> load()
  end

  defp open_tab(socket, tab), do: socket |> assign(:tab, tab) |> load()

  defp assign_form(socket, operation, submission, params \\ %{}, message \\ nil) do
    key = if operation == :note, do: :note_form, else: :task_form

    assign(socket, key, %{
      submission: submission,
      fields: to_form(params, as: operation),
      message: message
    })
  end

  defp form_event(socket, operation, event, submission, _)
       when event in ~w(retry_note_link retry_task_link),
       do: submit(socket, operation, submission, :retry)

  defp form_event(socket, operation, event, %{created_id: nil} = submission, params) do
    fields = params[Atom.to_string(operation)]

    case form_fields(operation, fields) do
      :invalid ->
        socket

      fields when event in ~w(change_task change_note) ->
        assign_form(socket, operation, submission, fields)

      fields ->
        submit(socket, operation, submission, fields)
    end
  end

  defp form_event(socket, _, _, _, _), do: socket

  defp form_fields(:note, %{"title" => title, "body" => body})
       when is_binary(title) and is_binary(body),
       do: %{"title" => title, "body" => body}

  defp form_fields(:task, %{"title" => title} = params) when is_binary(title) do
    if is_nil(params["due"]) or is_binary(params["due"]),
      do: Map.take(params, ~w(title due)),
      else: :invalid
  end

  defp form_fields(_, _), do: :invalid

  defp submit(socket, operation, submission, params) do
    record = socket.assigns.tab_record

    case RecordSubmission.submit(
           socket.assigns.session,
           operation,
           record,
           submission.token,
           params
         ) do
      {:ok, receipt} ->
        next = RecordSubmission.open(socket.assigns.actor, operation, record)

        socket
        |> assign_form(operation, next)
        |> push_event("record-submission", %{
          operation: operation,
          previous: submission.token,
          pending: nil
        })
        |> put_flash(:info, confirmation(operation, receipt, params))
        |> load()

      {:error, {:unlinked, pending, message}} ->
        socket
        |> assign_form(operation, pending, %{}, message)
        |> push_event("record-submission", %{
          operation: operation,
          previous: submission.token,
          pending: pending.token
        })

      {:error, message} ->
        fields = if params == :retry, do: %{}, else: params

        socket
        |> assign_form(operation, submission, fields, message)
        |> clear_refused_creation(operation, submission)
    end
  end

  # A previous attempt may already have succeeded if its reply was lost.
  defp clear_refused_creation(
         socket,
         operation,
         %{created_id: nil, recovered?: false} = submission
       ) do
    push_event(socket, "record-submission", %{
      operation: operation,
      previous: submission.token,
      pending: nil
    })
  end

  defp clear_refused_creation(socket, _, _), do: socket

  defp confirmation(operation, %{duplicate: true}, fields) when is_map(fields),
    do: "This #{operation} was already saved. Retry edits were not applied."

  defp confirmation(operation, %{duplicate: true}, _),
    do: "This #{operation} link was already processed."

  defp confirmation(:task, _, :retry), do: "Task linked"
  defp confirmation(:task, _, _), do: "Task created"
  defp confirmation(:note, _, :retry), do: "Note linked"
  defp confirmation(:note, _, _), do: "Note written"

  defp result(socket, {:ok, _receipt}), do: socket
  defp result(socket, {:error, message}), do: put_flash(socket, :error, message)

  defp record_link(%{assigns: %{tab_record: %{kind: kind, id: id}}}), do: %{"#{kind}_id" => id}

  @doc "The tabs, on a band across the record's content, with the open one's panel under it."
  attr :tab, :string, required: true
  attr :result, :any, required: true
  attr :denied, :any, required: true
  attr :actor, :any, required: true
  attr :note_form, :any, required: true
  attr :task_form, :any, required: true
  attr :uploads, :map, required: true
  attr :files_trash, :boolean, required: true
  attr :files_title, :string, required: true

  def tabs(assigns) do
    assigns = assign(assigns, :tabs, visible_tabs(assigns.actor, assigns.denied))

    ~H"""
    <section :if={@tabs != []} id="record-tabs" class="flex flex-col">
      <div
        role="tablist"
        aria-label="Record tabs"
        class="flex flex-wrap gap-x-5 border-b border-line-faint bg-surface-1 px-4 md:px-6"
      >
        <button
          :for={{key, label, _} <- @tabs}
          id={"tab-#{key}"}
          role="tab"
          type="button"
          phx-click="tab"
          phx-value-tab={key}
          class={[
            "-mb-px flex h-11 items-center border-b-2 text-[13px] transition-colors",
            if(@tab == key,
              do: "border-accent-ink font-medium text-fg",
              else: "border-transparent text-fg-secondary hover:text-fg"
            )
          ]}
          aria-selected={to_string(@tab == key)}
        >
          {label}
        </button>
      </div>

      <div
        :if={@result != :denied}
        id={"tab-panel-#{@tab}"}
        role="tabpanel"
        class="flex flex-col gap-4 p-4 md:p-6"
      >
        <RecordPanel.content :let={rows} :if={@tab != "files"} result={@result}>
          <.activities :if={@tab == "timeline"} rows={rows} />
          <.notes :if={@tab == "notes"} rows={rows} actor={@actor} form={@note_form} />
          <.tasks :if={@tab == "tasks"} rows={rows} actor={@actor} form={@task_form} />
          <.emails :if={@tab == "emails"} rows={rows} />
          <.meetings
            :if={@tab == "meetings"}
            rows={rows}
            show_files={List.keymember?(@tabs, "files", 0)}
          />
        </RecordPanel.content>
        <Files.files
          :if={@tab == "files"}
          result={@result}
          uploads={@uploads}
          trash={@files_trash}
          actor={@actor}
          title={@files_title}
        />
      </div>
    </section>
    """
  end

  @doc """
  A record's timeline (`#timeline`): each activity with its kind's icon, what happened, who did
  it, and when. With `links`, an activity about a note or a task links to it.
  """
  attr :rows, :list, required: true
  attr :links, :boolean, default: true

  def activities(assigns) do
    ~H"""
    <.empty :if={@rows == []} id="timeline-empty">Nothing has happened here yet.</.empty>
    <.panel :if={@rows != []} class="px-4 py-1">
      <ol id="timeline">
        <li
          :for={row <- @rows}
          id={"activity-#{row.activity_id}"}
          class="flex items-start gap-3 border-b border-line-faint py-3 last:border-b-0"
        >
          <span class="grid size-7 shrink-0 place-items-center rounded-md border border-line-soft text-fg-secondary">
            <.icon name={activity_icon(row.name)} class="size-4" />
          </span>
          <span class="flex min-w-0 flex-1 flex-col gap-0.5">
            <span>
              {activity_label(row.name)}
              <.link
                :if={@links && row.linked_record_id && linked_path(row.name, row.linked_record_id)}
                navigate={linked_path(row.name, row.linked_record_id)}
                class="text-accent-ink hover:underline"
              >
                open
              </.link>
            </span>
            <span :if={row.workspace_member_id} class="text-[12px] text-fg-tertiary">
              by <span class="eh-record">{row.workspace_member_id}</span>
            </span>
          </span>
          <span class="shrink-0 text-[12px] tabular-nums text-fg-tertiary">
            {Records.at(row.happened_at)}
          </span>
        </li>
      </ol>
    </.panel>
    """
  end

  attr :actor, :any, required: true
  attr :form, :any, required: true
  attr :operation, :string, required: true
  attr :path, :string, required: true
  slot :inner_block, required: true

  defp submission(assigns) do
    ~H"""
    <.panel :if={@form.submission.created_id} class="flex flex-wrap items-center gap-3 p-4">
      <div id={"#{@operation}-unlinked"} role="alert" class="min-w-0 flex-1">
        <p class="font-medium">
          {String.capitalize(@operation)} saved. Link to this record unconfirmed.
        </p>
        <p class="text-fg-secondary">
          {@form.message || "Check the record before retrying the link."}
        </p>
        <.link
          :if={ContractCall.can?(@actor, "crm.find_#{@operation}")}
          navigate={@path}
          class="text-accent-ink underline"
        >Open {@operation}</.link>
      </div>
      <.button
        :if={ContractCall.can?(@actor, "crm.link_#{@operation}")}
        type="button"
        id={"retry-#{@operation}-link"}
        phx-click={"retry_#{@operation}_link"}
        phx-value-submission={@form.submission.token}
        variant="primary"
      >Retry link</.button>
    </.panel>
    <p
      :if={
        @form.submission.recovered? and is_nil(@form.submission.created_id) and
          not can_write?(@actor, @operation)
      }
      id={"#{@operation}-recovery-help"}
      role="status"
    >
      Your permissions changed. Check {String.capitalize(@operation)}s for the saved {@operation} before trying again. If you have link access, link it from its page.
    </p>
    <.panel :if={is_nil(@form.submission.created_id) and can_write?(@actor, @operation)} class="p-4">
      <p :if={@form.submission.recovered?} id={"#{@operation}-unconfirmed"} role="status" class="mb-3">
        The reply was interrupted. Check the list below or retry with the original details.
        If the {@operation} was already saved, edits here won’t update it.
      </p>
      <p :if={@form.message} role="alert">{@form.message}</p>
      {render_slot(@inner_block)}
    </.panel>
    """
  end

  attr :rows, :list, required: true
  attr :actor, :any, required: true
  attr :form, :any, required: true

  defp notes(assigns) do
    ~H"""
    <.submission
      actor={@actor}
      form={@form}
      operation="note"
      path={@form.submission.created_id && ~p"/notes/#{@form.submission.created_id}"}
    >
      <.form
        for={@form.fields}
        id="add-note"
        phx-submit="add_note"
        phx-change="change_note"
        data-record-submission="note"
      >
        <input type="hidden" name="submission" value={@form.submission.token} />
        <.input field={@form.fields[:title]} label="Title" />
        <.input field={@form.fields[:body]} type="textarea" label="Note" />
        <.button id="add-note-submit" variant="primary">{if @form.submission.recovered?,
          do: "Retry submission",
          else: "Write the note"}</.button>
      </.form>
    </.submission>
    <.empty :if={@rows == []} id="notes-empty">No notes yet.</.empty>
    <ul id="record-notes" class="grid gap-4 sm:grid-cols-2">
      <li :for={note <- @rows} id={"record-note-#{note.note_id}"}>
        <.panel class="flex h-full flex-col gap-2 p-4">
          <.link
            navigate={~p"/notes/#{note.note_id}"}
            class="text-[15px] font-medium hover:underline"
          >
            {Records.name(note.title, "Untitled note")}
          </.link>
          <div class="mt-auto flex items-center justify-between gap-2">
            <span class="text-[12px] tabular-nums text-fg-tertiary">{Records.at(note.added_at)}</span>
            <button
              :if={ContractCall.can?(@actor, "crm.unlink_note")}
              id={"unlink-note-#{note.note_id}"}
              type="button"
              phx-click="unlink"
              phx-value-what="note"
              phx-value-id={note.note_id}
              class="btn btn-ghost btn-xs"
            >
              Unlink
            </button>
          </div>
        </.panel>
      </li>
    </ul>
    """
  end

  attr :rows, :list, required: true
  attr :actor, :any, required: true
  attr :form, :any, required: true

  defp tasks(assigns) do
    ~H"""
    <.submission
      actor={@actor}
      form={@form}
      operation="task"
      path={@form.submission.created_id && ~p"/tasks/#{@form.submission.created_id}"}
    >
      <.form
        for={@form.fields}
        id="add-task"
        phx-submit="add_task"
        phx-change="change_task"
        data-record-submission="task"
        class="flex flex-wrap items-end gap-3"
      >
        <input type="hidden" name="submission" value={@form.submission.token} />
        <div class="min-w-0 basis-56 grow"><.input field={@form.fields[:title]} label="Task" /></div>
        <.input field={@form.fields[:due]} type="date" label="Due" />
        <div class="pb-3">
          <.button id="add-task-submit" variant="primary">{if @form.submission.recovered?,
            do: "Retry submission",
            else: "Add the task"}</.button>
        </div>
      </.form>
    </.submission>
    <.empty :if={@rows == []} id="tasks-empty">No tasks yet.</.empty>
    <.panel :if={@rows != []}>
      <ul id="record-tasks">
        <li
          :for={task <- @rows}
          id={"record-task-#{task.task_id}"}
          class="flex items-center gap-3 border-b border-line-faint px-4 py-3 last:border-b-0"
        >
          <input
            :if={ContractCall.can?(@actor, "crm.change_task_status")}
            id={"complete-task-#{task.task_id}"}
            type="checkbox"
            class="checkbox checkbox-sm"
            aria-label={"Done: #{Records.name(task.title, "Untitled task")}"}
            checked={task.status == :done}
            phx-click="complete_task"
            phx-value-id={task.task_id}
            phx-value-status={if(task.status == :done, do: "todo", else: "done")}
          />
          <.link
            navigate={~p"/tasks/#{task.task_id}"}
            class={[
              "min-w-0 flex-1 truncate hover:underline",
              task.status == :done && "text-fg-tertiary line-through"
            ]}
          >
            {Records.name(task.title, "Untitled task")}
          </.link>
          <.member id={task.assignee_id} />
          <span class="text-[12px] tabular-nums text-fg-tertiary">{CrmWeb.TaskForm.label(task)}</span>
        </li>
      </ul>
    </.panel>
    """
  end

  attr :rows, :list, required: true

  defp emails(assigns) do
    ~H"""
    <.empty :if={@rows == []} id="emails-empty">No emails name this record.</.empty>
    <.panel :if={@rows != []}>
      <ul id="record-emails">
        <li
          :for={email <- @rows}
          id={"email-#{email.message_id}"}
          class="grid gap-x-3 gap-y-0.5 border-b border-line-faint px-4 py-3 last:border-b-0 sm:grid-cols-[minmax(0,12rem)_minmax(0,1fr)_auto]"
        >
          <span class="truncate font-medium">{participants(email.participants)}</span>
          <span class="truncate">
            <span class="font-medium">{email.subject || "(no subject shared)"}</span>
            <span class="text-fg-tertiary">
              · {if(email.direction == :outgoing, do: "Sent", else: "Received")}
            </span>
          </span>
          <span class="text-[12px] tabular-nums text-fg-tertiary sm:text-right">
            {Records.at(email.received_at)}
          </span>
        </li>
      </ul>
    </.panel>
    """
  end

  attr :rows, :list, required: true

  attr :show_files, :boolean, required: true

  defp meetings(assigns) do
    ~H"""
    <.empty :if={@rows == []} id="meetings-empty">No meetings name this record.</.empty>
    <.panel :if={@rows != []}>
      <ul id="record-meetings">
        <li
          :for={meeting <- @rows}
          id={"meeting-#{meeting.calendar_event_id}"}
          class="flex items-center gap-4 border-b border-line-faint px-4 py-3.5 last:border-b-0"
        >
          <span class="flex w-12 shrink-0 flex-col items-center">
            <.group_label>{month(meeting.starts_at)}</.group_label>
            <span class="text-[20px] font-medium">{day_of_month(meeting.starts_at)}</span>
          </span>
          <span aria-hidden="true" class="w-0.5 self-stretch bg-accent-ink" />
          <span class="flex min-w-0 flex-1 flex-col gap-0.5">
            <span class="font-medium">{meeting.title || "(no title shared)"}</span>
            <span class="text-[12px] text-fg-tertiary">
              {Records.at(meeting.starts_at)} · {participants(meeting.participants)}
            </span>
          </span>
          <button
            :if={@show_files && meeting.files_allowed?}
            id={"meeting-files-#{meeting.calendar_event_id}"}
            type="button"
            phx-click="meeting_files"
            phx-value-id={meeting.calendar_event_id}
            class="btn btn-ghost btn-xs"
          >
            Files
          </button>
        </li>
      </ul>
    </.panel>
    """
  end

  defp month(%DateTime{} = at), do: Calendar.strftime(at, "%b")
  defp month(_none), do: nil

  defp day_of_month(%DateTime{day: day}), do: day
  defp day_of_month(_none), do: nil

  # The icon of an activity named `<object>.<event>`, by its object.
  defp activity_icon(name) do
    case name |> String.split(".", parts: 2) |> hd() do
      "note" -> "hero-document-text"
      "task" -> "hero-check-circle"
      kind when kind in ~w(email thread) -> "hero-envelope"
      "meeting" -> "hero-calendar"
      _record -> "hero-pencil-square"
    end
  end

  defp can_write?(actor, what),
    do:
      ContractCall.can?(actor, "crm.create_#{what}") and
        ContractCall.can?(actor, "crm.link_#{what}")

  defp participants(list) do
    list
    |> Enum.map(&(Records.get(&1, :display_name) || Records.get(&1, :handle)))
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  @doc "What an activity named `<object>.<event>` says, by the event's label in its contract."
  @spec activity_label(String.t()) :: String.t()
  def activity_label(name) do
    with [object, event] <- String.split(name, ".", parts: 2),
         contract when contract != nil <- @objects[object],
         %{label: label} <-
           Enum.find(
             EhosContract.Model.fetch(contract).events,
             &(Atom.to_string(&1.name) == event)
           ) do
      label
    else
      _unknown -> name |> String.replace([".", "_"], " ") |> String.capitalize()
    end
  end

  defp linked_path(name, id) do
    cond do
      String.starts_with?(name, "note.") -> ~p"/notes/#{id}"
      String.starts_with?(name, "task.") -> ~p"/tasks/#{id}"
      true -> nil
    end
  end
end

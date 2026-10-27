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

  import Phoenix.LiveView, only: [attach_hook: 4, put_flash: 3]

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.Records

  @tabs [
    {"timeline", "Timeline"},
    {"notes", "Notes"},
    {"tasks", "Tasks"},
    {"emails", "Emails"},
    {"meetings", "Meetings"},
    {"files", "Files"}
  ]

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
    socket
    |> assign(:tab_record, %{kind: kind, id: record_id})
    |> assign(:tab, "timeline")
    |> assign(:tab_rows, [])
    |> assign(:note_form, to_form(%{"title" => "", "body" => ""}, as: :note))
    |> assign(:task_form, to_form(%{"title" => "", "due" => ""}, as: :task))
    |> assign(:files_title, "Files")
    |> attach_hook(:record_tabs, :handle_event, &handle_event/3)
    |> CrmWeb.Live.Files.mount(:"#{kind}_id", record_id)
    |> load()
  end

  @doc "Reads the open tab's rows again."
  @spec load(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def load(%{assigns: %{tab: "files"}} = socket),
    do: socket |> assign(:tab_rows, []) |> CrmWeb.Live.Files.load()

  def load(%{assigns: %{tab: tab, tab_record: %{id: id}}} = socket) do
    query =
      case tab do
        "timeline" -> "crm.timeline"
        "notes" -> "crm.notes_of_record"
        "tasks" -> "crm.tasks_of_record"
        "emails" -> "crm.emails_of_record"
        "meetings" -> "crm.meetings_of_record"
      end

    assign(socket, :tab_rows, ContractCall.rows(socket, query, %{record_id: id}))
  end

  @doc false
  def handle_event("tab", %{"tab" => "files"}, socket) do
    %{kind: kind, id: id} = socket.assigns.tab_record

    {:halt,
     socket
     |> assign(tab: "files", files_title: "Files")
     |> CrmWeb.Live.Files.target(:"#{kind}_id", id)
     |> load()}
  end

  def handle_event("tab", %{"tab" => tab}, socket)
      when tab in ~w(timeline notes tasks emails meetings),
      do: {:halt, socket |> assign(:tab, tab) |> load()}

  # A meeting's files: its recording, its transcript.
  def handle_event("meeting_files", %{"id" => id, "title" => title}, socket) do
    {:halt,
     socket
     |> assign(tab: "files", files_title: "Files of #{title}")
     |> CrmWeb.Live.Files.target(:calendar_event_id, id)
     |> load()}
  end

  def handle_event("add_note", %{"note" => params}, socket) do
    input = %{title: Records.blank(params["title"]), body: body(params["body"])}

    {:halt,
     create_and_link(socket, "crm.create_note", input, :note_id, "crm.link_note", "Note written")}
  end

  def handle_event("add_task", %{"task" => params}, socket) do
    input = %{
      title: Records.blank(params["title"]),
      due_at: Records.date(params["due"]),
      assignee_id: socket.assigns.actor.subject
    }

    {:halt,
     create_and_link(socket, "crm.create_task", input, :task_id, "crm.link_task", "Task created")}
  end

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

  def handle_event(_event, _params, socket), do: {:cont, socket}

  defp create_and_link(socket, create, input, identity, link, done) do
    with {:ok, receipt} <- ContractCall.command(socket, create, input),
         id = Map.fetch!(receipt.identity, identity),
         {:ok, _} <-
           ContractCall.command(socket, link, Map.put(record_link(socket), identity, id)) do
      socket
      |> put_flash(:info, done)
      |> assign(:note_form, to_form(%{"title" => "", "body" => ""}, as: :note))
      |> assign(:task_form, to_form(%{"title" => "", "due" => ""}, as: :task))
      |> load()
    else
      {:error, message} -> put_flash(socket, :error, message)
    end
  end

  defp result(socket, {:ok, _receipt}), do: socket
  defp result(socket, {:error, message}), do: put_flash(socket, :error, message)

  defp record_link(%{assigns: %{tab_record: %{kind: kind, id: id}}}), do: %{"#{kind}_id" => id}

  defp body(text) do
    case Records.blank(text) do
      nil -> nil
      text -> %{markdown: text}
    end
  end

  @doc "The tabs, with the open one's content."
  attr :tab, :string, required: true
  attr :rows, :list, required: true
  attr :actor, :any, required: true
  attr :note_form, :any, required: true
  attr :task_form, :any, required: true
  attr :files, :list, required: true
  attr :uploads, :map, required: true
  attr :files_trash, :boolean, required: true
  attr :files_title, :string, required: true

  def tabs(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <section id="record-tabs" class="space-y-4">
      <div role="tablist" class="tabs tabs-border">
        <button
          :for={{key, label} <- @tabs}
          id={"tab-#{key}"}
          role="tab"
          type="button"
          phx-click="tab"
          phx-value-tab={key}
          class={["tab", @tab == key && "tab-active"]}
          aria-selected={to_string(@tab == key)}
        >
          {label}
        </button>
      </div>

      <div id={"tab-panel-#{@tab}"} role="tabpanel">
        <.timeline :if={@tab == "timeline"} rows={@rows} />
        <.notes :if={@tab == "notes"} rows={@rows} actor={@actor} form={@note_form} />
        <.tasks :if={@tab == "tasks"} rows={@rows} actor={@actor} form={@task_form} />
        <.emails :if={@tab == "emails"} rows={@rows} />
        <.meetings :if={@tab == "meetings"} rows={@rows} />
        <CrmWeb.Live.Files.files
          :if={@tab == "files"}
          files={@files}
          uploads={@uploads}
          trash={@files_trash}
          actor={@actor}
          title={@files_title}
        />
      </div>
    </section>
    """
  end

  attr :rows, :list, required: true

  defp timeline(assigns) do
    ~H"""
    <.empty :if={@rows == []} id="timeline-empty">Nothing has happened here yet.</.empty>
    <ol id="timeline" class="space-y-3">
      <li :for={row <- @rows} id={"activity-#{row.activity_id}"} class="flex gap-3">
        <span class="eh-caption text-fg-tertiary w-36 shrink-0">{Records.at(row.happened_at)}</span>
        <span class="eh-body">
          {activity_label(row.name)}
          <.link
            :if={row.linked_record_id && linked_path(row.name, row.linked_record_id)}
            navigate={linked_path(row.name, row.linked_record_id)}
            class="text-accent-ink"
          >
            open
          </.link>
          <span :if={row.workspace_member_id} class="eh-caption text-fg-tertiary">
            by <span class="eh-record">{row.workspace_member_id}</span>
          </span>
        </span>
      </li>
    </ol>
    """
  end

  attr :rows, :list, required: true
  attr :actor, :any, required: true
  attr :form, :any, required: true

  defp notes(assigns) do
    ~H"""
    <.form
      :if={can_write?(@actor, "note")}
      for={@form}
      id="add-note"
      phx-submit="add_note"
      class="space-y-2"
    >
      <.input field={@form[:title]} label="Title" />
      <.input field={@form[:body]} type="textarea" label="Note" />
      <.button id="add-note-submit" variant="primary">Write the note</.button>
    </.form>
    <.empty :if={@rows == []} id="notes-empty">No notes yet.</.empty>
    <ul id="record-notes" class="divide-y divide-line-faint">
      <li :for={note <- @rows} id={"record-note-#{note.note_id}"} class="flex justify-between py-3">
        <div>
          <.link navigate={~p"/notes/#{note.note_id}"} class="eh-body">
            {Records.name(note.title, "Untitled note")}
          </.link>
          <p class="eh-caption text-fg-tertiary">{Records.at(note.added_at)}</p>
        </div>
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
      </li>
    </ul>
    """
  end

  attr :rows, :list, required: true
  attr :actor, :any, required: true
  attr :form, :any, required: true

  defp tasks(assigns) do
    ~H"""
    <.form
      :if={can_write?(@actor, "task")}
      for={@form}
      id="add-task"
      phx-submit="add_task"
      class="flex flex-wrap items-end gap-2"
    >
      <.input field={@form[:title]} label="Task" />
      <.input field={@form[:due]} type="date" label="Due" />
      <.button id="add-task-submit" variant="primary">Add the task</.button>
    </.form>
    <.empty :if={@rows == []} id="tasks-empty">No tasks yet.</.empty>
    <ul id="record-tasks" class="divide-y divide-line-faint">
      <li :for={task <- @rows} id={"record-task-#{task.task_id}"} class="flex items-center gap-3 py-3">
        <input
          :if={ContractCall.can?(@actor, "crm.change_task_status")}
          id={"complete-task-#{task.task_id}"}
          type="checkbox"
          class="checkbox checkbox-sm"
          checked={task.status == :done}
          phx-click="complete_task"
          phx-value-id={task.task_id}
          phx-value-status={if(task.status == :done, do: "todo", else: "done")}
        />
        <.link navigate={~p"/tasks/#{task.task_id}"} class="eh-body flex-1">
          {Records.name(task.title, "Untitled task")}
        </.link>
        <span class="eh-caption text-fg-tertiary">{Records.day(task.due_at)}</span>
      </li>
    </ul>
    """
  end

  attr :rows, :list, required: true

  defp emails(assigns) do
    ~H"""
    <.empty :if={@rows == []} id="emails-empty">No emails name this record.</.empty>
    <ul id="record-emails" class="divide-y divide-line-faint">
      <li :for={email <- @rows} id={"email-#{email.message_id}"} class="py-3">
        <p class="eh-body">{email.subject || "(no subject shared)"}</p>
        <p class="eh-caption text-fg-tertiary">
          {if(email.direction == :outgoing, do: "Sent", else: "Received")} {Records.at(
            email.received_at
          )} · {participants(email.participants)}
        </p>
      </li>
    </ul>
    """
  end

  attr :rows, :list, required: true

  defp meetings(assigns) do
    ~H"""
    <.empty :if={@rows == []} id="meetings-empty">No meetings name this record.</.empty>
    <ul id="record-meetings" class="divide-y divide-line-faint">
      <li :for={meeting <- @rows} id={"meeting-#{meeting.calendar_event_id}"} class="py-3">
        <div class="flex items-center justify-between">
          <p class="eh-body">{meeting.title || "(no title shared)"}</p>
          <button
            id={"meeting-files-#{meeting.calendar_event_id}"}
            type="button"
            phx-click="meeting_files"
            phx-value-id={meeting.calendar_event_id}
            phx-value-title={meeting.title || "the meeting"}
            class="btn btn-ghost btn-xs"
          >
            Files
          </button>
        </div>
        <p class="eh-caption text-fg-tertiary">
          {Records.at(meeting.starts_at)} · {participants(meeting.participants)}
        </p>
      </li>
    </ul>
    """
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
             EhOsContract.Model.fetch(contract).events,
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

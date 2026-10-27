defmodule CrmWeb.TaskLive do
  @moduledoc """
  A task's page: its title, text and due date, changed in place; its status and assignee; the
  records it is linked to, linked and unlinked here; and its timeline. From here it is deleted
  to the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, LinkTargets, Records, RecordTabs}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(:task_id, id) |> assign(:editing, false) |> load()

    case socket.assigns.task do
      nil ->
        {:ok, socket |> put_flash(:error, "No such task") |> push_navigate(to: ~p"/tasks")}

      task ->
        {:ok,
         socket
         |> assign(:page_title, Records.name(task.title, "Task"))
         |> LinkTargets.assign_targets()
         |> CrmWeb.Live.Files.mount(:task_id, id)}
    end
  end

  defp load(socket) do
    id = socket.assigns.task_id

    socket
    |> assign(:task, ContractCall.row(socket, "crm.find_task", %{task_id: id}))
    |> assign(:timeline, ContractCall.rows(socket, "crm.timeline", %{record_id: id}))
  end

  @impl true
  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, form: edit_form(socket.assigns.task))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :editing, false)}

  def handle_event("save", %{"task" => params}, socket) do
    body = Records.to_map(socket.assigns.task.body) || %{}

    input = %{
      task_id: socket.assigns.task_id,
      title: Records.blank(params["title"]),
      body: body |> Map.put(:markdown, Records.blank(params["body"])) |> Map.delete(:tiptap),
      due_at: Records.date(params["due"])
    }

    case ContractCall.command(socket, "crm.edit_task", input) do
      {:ok, _receipt} ->
        {:noreply,
         socket |> put_flash(:info, "Task changed") |> assign(:editing, false) |> load()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :task))}
    end
  end

  def handle_event("status", %{"status" => status}, socket),
    do:
      command(
        socket,
        "crm.change_task_status",
        %{task_id: socket.assigns.task_id, status: Labels.parse(:task_status, status)},
        "Status changed"
      )

  def handle_event("assign", %{"to" => to}, socket) do
    assignee = if to == "me", do: socket.assigns.actor.subject

    command(
      socket,
      "crm.assign_task",
      %{task_id: socket.assigns.task_id, assignee_id: assignee},
      "Assignee changed"
    )
  end

  def handle_event("link", %{"record" => record}, socket),
    do: link(socket, "crm.link_task", record, "Linked")

  def handle_event("unlink", %{"record" => record}, socket),
    do: link(socket, "crm.unlink_task", record, "Unlinked")

  def handle_event("delete", _params, socket),
    do:
      command(
        socket,
        "crm.delete_task",
        %{task_id: socket.assigns.task_id},
        "Task deleted to the trash"
      )

  def handle_event("restore", _params, socket),
    do: command(socket, "crm.restore_task", %{task_id: socket.assigns.task_id}, "Task restored")

  def handle_event("destroy", _params, socket) do
    case ContractCall.command(socket, "crm.destroy_task", %{task_id: socket.assigns.task_id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Task deleted for good")
         |> push_navigate(to: ~p"/tasks?trash=true")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp link(socket, name, record, done) do
    case LinkTargets.fields(record) do
      nil -> {:noreply, put_flash(socket, :error, "Choose a record first.")}
      fields -> command(socket, name, Map.put(fields, "task_id", socket.assigns.task_id), done)
    end
  end

  defp command(socket, name, input, done) do
    case ContractCall.command(socket, name, input) do
      {:ok, _receipt} -> {:noreply, socket |> put_flash(:info, done) |> load()}
      {:error, message} -> {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  defp edit_form(task),
    do:
      to_form(
        %{
          "title" => task.title,
          "body" => Records.get(task.body, :markdown),
          "due" => Records.day(task.due_at)
        },
        as: :task
      )

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.task.deleted_at != nil)

    ~H"""
    <Layouts.crm flash={@flash} current={:tasks} favorites={@favorites}>
      <.record_title
        eyebrow="Task"
        title={Records.name(@task.title, "Untitled task")}
        deleted={@deleted}
      >
        <:actions>
          <.favorite_button kind="task" id={@task_id} favorites={@favorite_keys} />
          <.button
            :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_task")}
            id="edit-task"
            phx-click="edit"
          >
            Edit
          </.button>
          <.button
            :if={!@deleted && ContractCall.can?(@actor, "crm.delete_task")}
            id="delete-task"
            phx-click="delete"
            data-confirm="Delete this task to the trash?"
          >
            Delete
          </.button>
          <.button
            :if={@deleted && ContractCall.can?(@actor, "crm.restore_task")}
            id="restore-task"
            phx-click="restore"
            variant="primary"
          >
            Restore
          </.button>
          <.button
            :if={@deleted && ContractCall.can?(@actor, "crm.destroy_task")}
            id="destroy-task"
            phx-click="destroy"
            data-confirm="Delete this for good? It cannot be restored."
            class="btn btn-error btn-soft"
          >
            Delete for good
          </.button>
        </:actions>
      </.record_title>

      <.form :if={@editing} for={@form} id="task-form" phx-submit="save" class="space-y-3">
        <.input field={@form[:title]} label="Task" />
        <.input field={@form[:due]} type="date" label="Due" />
        <.input field={@form[:body]} type="textarea" label="Details" rows="6" />
        <div class="flex gap-2">
          <.button id="task-form-submit" variant="primary">Save</.button>
          <.button type="button" phx-click="cancel">Cancel</.button>
        </div>
      </.form>

      <.list :if={!@editing}>
        <:item title="Status">
          <span id="task-status" class="badge">{Labels.status(@task.status)}</span>
          <.form
            :if={!@deleted && ContractCall.can?(@actor, "crm.change_task_status")}
            for={%{}}
            id="task-status-form"
            phx-change="status"
            class="mt-2 w-48"
          >
            <.input
              type="select"
              name="status"
              value={Atom.to_string(@task.status)}
              options={Labels.options(:task_status)}
            />
          </.form>
        </:item>
        <:item title="Due">{Records.day(@task.due_at)}</:item>
        <:item title="Assignee">
          <span id="task-assignee" class="eh-record">{@task.assignee_id || "Nobody"}</span>
          <span :if={!@deleted && ContractCall.can?(@actor, "crm.assign_task")}>
            <button
              :if={@task.assignee_id != @actor.subject}
              id="assign-me"
              type="button"
              phx-click="assign"
              phx-value-to="me"
              class="btn btn-ghost btn-xs"
            >
              Give it to me
            </button>
            <button
              :if={@task.assignee_id}
              id="assign-none"
              type="button"
              phx-click="assign"
              phx-value-to="nobody"
              class="btn btn-ghost btn-xs"
            >
              Take it back
            </button>
          </span>
        </:item>
        <:item title="Details">
          <span class="whitespace-pre-wrap">{Records.get(@task.body, :markdown)}</span>
        </:item>
      </.list>

      <LinkTargets.linked
        links={LinkTargets.of(@task)}
        names={@target_names}
        options={@target_options}
        can_link={!@deleted && ContractCall.can?(@actor, "crm.link_task")}
        can_unlink={!@deleted && ContractCall.can?(@actor, "crm.unlink_task")}
      />

      <CrmWeb.Live.Files.files files={@files} uploads={@uploads} trash={@files_trash} actor={@actor} />

      <section class="space-y-2">
        <h2 class="eh-h3">Timeline</h2>
        <ol id="timeline" class="space-y-2">
          <li :for={row <- @timeline} id={"activity-#{row.activity_id}"} class="flex gap-3">
            <span class="eh-caption text-fg-tertiary w-36 shrink-0">{Records.at(row.happened_at)}</span>
            <span class="eh-body">{RecordTabs.activity_label(row.name)}</span>
          </li>
        </ol>
      </section>
    </Layouts.crm>
    """
  end
end

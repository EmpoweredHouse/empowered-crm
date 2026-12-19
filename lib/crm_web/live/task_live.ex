defmodule CrmWeb.TaskLive do
  @moduledoc """
  A task's page: its title, text and due date, changed in place; its status and assignee; the
  records it is linked to, linked and unlinked here; and its timeline. From here it is deleted
  to the trash, and restored from it.
  """

  use CrmWeb, :live_view

  alias CrmWeb.{ContractCall, TaskAssignment, TaskForm}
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
         |> assign(:assignment_id, Ecto.UUID.generate())
         |> reset_assignment()
         |> assign(:page_title, Records.name(task.title, "Task"))
         |> LinkTargets.assign_targets()
         |> CrmWeb.Live.Files.mount(:task_id, id)}
    end
  end

  defp load(socket) do
    id = socket.assigns.task_id

    task =
      with {:ok, actor} <- ContractCall.actor(socket),
           {:ok, row} <- CrmWeb.RecordQuery.current().read(actor, "crm.find_task", %{task_id: id}) do
        row
      else
        _ -> nil
      end

    socket
    |> assign(:task, task)
    |> assign(:timeline, ContractCall.rows(socket, "crm.timeline", %{record_id: id}))
  end

  @impl true
  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, editing: true, form: edit_form(socket, socket.assigns.task))}

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :editing, false)}

  def handle_event("draft", %{"task" => params}, socket) do
    {:noreply, assign(socket, editing: true, form: to_form(params, as: :task))}
  end

  def handle_event("save", %{"task" => params}, socket) do
    body = Records.to_map(socket.assigns.task.body) || %{}

    input = %{
      task_id: socket.assigns.task_id,
      title: Records.blank(params["title"]),
      body: body |> Map.put(:markdown, Records.blank(params["body"])) |> Map.delete(:tiptap)
    }

    case TaskForm.submit(socket, params, input, socket.assigns.task) do
      {:changed, nil} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "The earlier edit succeeded. Later changes were not saved. The task is unavailable."
         )
         |> push_navigate(to: ~p"/tasks")}

      {:changed, id} ->
        draft = Map.put(params, "submission", TaskForm.token(socket, id))

        {:noreply,
         socket
         |> put_flash(
           :error,
           "The earlier edit succeeded. Later changes were not saved. Review your draft before saving again."
         )
         |> assign(editing: true, form: to_form(draft, as: :task))}

      {:ok, receipt} ->
        message = if receipt.duplicate, do: "Earlier edit confirmed", else: "Task changed"

        socket |> put_flash(:info, message) |> assign(:editing, false) |> reload()

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :task))}
    end
  end

  def handle_event("move_task", params, socket),
    do: socket |> CrmWeb.TaskMove.perform(params) |> reload()

  def handle_event("recover_assignment", params, socket) do
    token = params["submission"]

    case TaskAssignment.recover(socket.assigns.actor, socket.assigns.task_id, token) do
      nil ->
        {:noreply, assign(socket, :pending_assignment, %{choice: nil})}

      %{choice: choice} ->
        {:noreply, assign(socket, :pending_assignment, %{choice: choice, token: token})}
    end
  end

  def handle_event("dismiss_assignment", _, socket), do: {:noreply, reset_assignment(socket)}

  def handle_event("assign", params, socket) do
    socket =
      socket
      |> clear_flash()
      |> reset_assignment()
      |> push_event("assignment-result", %{submission: params["submission"]})

    case TaskAssignment.submit(socket, socket.assigns.task_id, params) do
      {:ok, message} -> socket |> put_flash(:info, message) |> reload()
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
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
      {:ok, _receipt} -> socket |> put_flash(:info, done) |> reload()
      {:error, message} -> socket |> put_flash(:error, message) |> reload()
    end
  end

  defp reload(socket) do
    updated = load(socket)

    if updated.assigns.task,
      do: {:noreply, updated},
      else: {:noreply, push_navigate(updated, to: ~p"/tasks")}
  end

  defp reset_assignment(socket) do
    %{actor: actor, task_id: id} = socket.assigns

    assign(socket,
      pending_assignment: nil,
      assign_me: TaskAssignment.token(actor, id, "me"),
      assign_none: TaskAssignment.token(actor, id, "nobody")
    )
  end

  defp edit_form(socket, task),
    do:
      to_form(
        %{
          "title" => task.title,
          "body" => Records.get(task.body, :markdown),
          "due" => TaskForm.value(task),
          "submission" => TaskForm.token(socket, task.task_id)
        },
        as: :task
      )

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :deleted, assigns.task.deleted_at != nil)

    ~H"""
    <Layouts.crm
      flash={@flash}
      palette={@palette}
      navigation={@navigation}
      favorites={@favorites}
      flush
    >
      <:title back={~p"/tasks"} parent="Tasks">{Records.name(@task.title, "Untitled task")}</:title>
      <:actions>
        <.favorite_button kind="task" id={@task_id} favorites={@favorite_keys} />
        <.button
          :if={!@deleted && !@editing && ContractCall.can?(@actor, "crm.edit_task")}
          id="edit-task"
          phx-click="edit"
        >
          <.icon name="hero-pencil-square" /> Edit
        </.button>
        <.button
          :if={!@deleted && ContractCall.can?(@actor, "crm.delete_task")}
          id="delete-task"
          phx-click="delete"
          data-confirm="Delete this task to the trash?"
          class="btn btn-ghost"
        >
          <.icon name="hero-trash" /> Delete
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

      <.record_page
        name={Records.name(@task.title, "Untitled task")}
        meta={Records.added_and_changed(@task)}
        deleted={@deleted}
      >
        <:aside>
          <.fields>
            <:field label="Status" icon="hero-check-circle">
              <.chip id="task-status">{Labels.status(@task.status)}</.chip>
              <CrmWeb.TaskMove.actions task={@task} actor={@actor} scope={:detail} />
              <CrmWeb.TaskMove.recovery />
            </:field>
            <:field label="Due" icon="hero-calendar">
              <span class="text-[12px] tabular-nums">{TaskForm.label(@task)}</span>
              <span :if={@task.due_group == :overdue} class="text-xs text-error">Overdue</span>
            </:field>
            <:field label="Assignee" icon="hero-user-circle">
              <span id="task-assignee" class="eh-record text-fg-secondary">
                {@task.assignee_id || "Nobody"}
              </span>
              <div
                :if={!@deleted && ContractCall.can?(@actor, "crm.assign_task")}
                id={"task-assignment-#{@assignment_id}"}
                data-task={@task_id}
                data-member={@actor.subject}
                phx-hook=".Assignment"
                class="mt-1 flex flex-wrap gap-1"
              >
                <%= if @pending_assignment do %>
                  <span role="status">
                    {if @pending_assignment.choice,
                      do: "No reply received. Retry may change the current assignee.",
                      else: "This assignment can no longer be retried. Check the current assignee."}
                  </span>
                  <button
                    :if={@pending_assignment.choice}
                    type="button"
                    id="retry-assignment"
                    class="btn btn-ghost btn-xs"
                    phx-click="assign"
                    phx-value-to={@pending_assignment.choice}
                    phx-value-submission={@pending_assignment.token}
                  >
                    {if @pending_assignment.choice == "me",
                      do: "Retry assigning to me",
                      else: "Retry clearing assignee"}
                  </button>
                  <button
                    type="button"
                    id="dismiss-assignment"
                    class="btn btn-ghost btn-xs"
                    phx-click="dismiss_assignment"
                  >Dismiss</button>
                <% else %>
                  <button
                    :if={@task.assignee_id != @actor.subject}
                    id="assign-me"
                    type="button"
                    phx-click="assign"
                    phx-value-to="me"
                    phx-value-submission={@assign_me}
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
                    phx-value-submission={@assign_none}
                    class="btn btn-ghost btn-xs"
                  >
                    Take it back
                  </button>
                <% end %>
              </div>
              <script :type={Phoenix.LiveView.ColocatedHook} name=".Assignment">
                export default {
                  mounted() {
                    // A new hook mounts on every join, even if the previous recovery never replied.
                    const {task, member} = this.el.dataset
                    const key = "crm:assignment:" + JSON.stringify([task, member])
                    let storage
                    try {
                      storage = sessionStorage
                    } catch {
                      this.el.textContent = "Enable tab storage to change the assignee."
                      return
                    }
                    const pending = () => storage.getItem(key)
                    this.handleEvent("assignment-result", ({submission}) => {
                      if (submission !== pending()) return
                      storage.removeItem(key)
                      this.el.inert = false
                    })
                    this.el.addEventListener("click", event => {
                      const button = event.target.closest("button")
                      if (!button) return
                      const token = button.getAttribute("phx-value-submission")
                      const unresolved = pending()
                      if (this.el.inert || event.detail > 1 || (unresolved && token && token !== unresolved)) {
                        event.stopPropagation()
                        return
                      }
                      if (token) {
                        try {
                          storage.setItem(key, token)
                          this.el.inert = true
                        } catch {
                          event.stopPropagation()
                          this.el.textContent = "Enable tab storage to change the assignee."
                        }
                      } else if (button.id === "dismiss-assignment") {
                        storage.removeItem(key)
                      }
                    })
                    const submission = pending()
                    if (submission) {
                      this.el.inert = true
                      this.el.style.visibility = "hidden"
                      this.pushEvent("recover_assignment", {submission}, () => {
                        this.el.style.visibility = ""
                        this.el.inert = false
                      })
                    }
                  }
                }
              </script>
            </:field>
          </.fields>
          <LinkTargets.linked
            links={LinkTargets.of(@task)}
            names={@target_names}
            options={@target_options}
            can_link={!@deleted && ContractCall.can?(@actor, "crm.link_task")}
            can_unlink={!@deleted && ContractCall.can?(@actor, "crm.unlink_task")}
          />
        </:aside>

        <div class="flex flex-col gap-6 p-4 md:p-6">
          <form :if={!@editing && !@deleted} id="task-form" phx-change="draft" hidden></form>
          <.panel :if={@editing} class="p-4">
            <.form for={@form} id="task-form" phx-change="draft" phx-submit="save">
              <input type="hidden" name="task[submission]" value={@form[:submission].value} />
              <.input field={@form[:title]} label="Task" />
              <.input
                field={@form[:due]}
                label="Due (YYYY-MM-DD or timestamp with offset)"
                placeholder="2026-12-18T14:30:00+01:00"
              />
              <.input field={@form[:body]} type="textarea" label="Details" rows="6" />
              <div class="flex gap-2 pt-2">
                <.button id="task-form-submit" variant="primary">Save</.button>
                <.button type="button" phx-click="cancel">Cancel</.button>
              </div>
            </.form>
          </.panel>

          <.panel :if={!@editing} class="flex flex-col gap-2 p-5">
            <.group_label>Details</.group_label>
            <p
              id="task-body"
              class="max-w-[70ch] whitespace-pre-wrap leading-relaxed"
              phx-no-format
            >{Records.get(@task.body, :markdown) || "No details yet."}</p>
          </.panel>

          <CrmWeb.Live.Files.files
            result={@panel_result}
            uploads={@uploads}
            trash={@files_trash}
            actor={@panel_actor}
          />

          <section class="flex flex-col gap-3">
            <h2 class="text-[14px] font-medium">Timeline</h2>
            <RecordTabs.activities rows={@timeline} links={false} />
          </section>
        </div>
      </.record_page>
    </Layouts.crm>
    """
  end
end

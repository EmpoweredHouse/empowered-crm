defmodule CrmWeb.TasksLive do
  @moduledoc """
  Every task, as a table: searched by title, filtered by status and to the signed-in member's
  own, sorted by a column, and the trash, from where a task is restored. A task is created here,
  given to its creator, and opened on its own page; it is marked done from the table.
  """

  use CrmWeb, :live_view

  alias Crm.Tasks.Deadline
  alias CrmWeb.{ContractCall, TaskForm}
  alias CrmWeb.Live.{Labels, Records}

  @sorts ~w(title status due assignee)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Tasks")
     |> assign(adding: socket.assigns.open_create?, recovery: nil)
     |> assign(:form, blank_form(socket))
     |> stream_configure(:tasks, dom_id: &"task-#{&1.task_id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:trash, params["trash"] == "true")
     |> assign(:q, params["q"] || "")
     |> assign(:status, Labels.parse(:task_status, params["status"]))
     |> assign(:mine, params["mine"] == "true")
     |> assign(:sort, if(params["sort"] in @sorts, do: params["sort"], else: "due"))
     |> assign(:dir, if(params["dir"] == "desc", do: "desc", else: "asc"))
     |> assign(:params, Map.take(params, ~w(q sort dir trash status mine)))
     |> load()}
  end

  defp load(socket) do
    %{trash: trash, q: q, sort: sort, dir: dir, status: status, mine: mine, actor: actor} =
      socket.assigns

    rows =
      socket
      |> ContractCall.rows("crm.list_tasks", %{in_trash: trash, status: status})
      |> Enum.filter(&(not mine or &1.assignee_id == actor.subject))
      |> Records.search(q, &[&1.title, Records.get(&1.body, :markdown)])
      |> sort_tasks(sort, dir)

    window = Deadline.window(EhosContract.Clock.now())

    socket
    |> assign(:window, window)
    |> assign(:count, length(rows))
    |> stream(:tasks, rows, reset: true)
  end

  defp sort_tasks(rows, "due", "asc"), do: rows

  defp sort_tasks(rows, "due", "desc") do
    {dated, undated} = Enum.split_while(rows, & &1.due_at)
    Enum.reverse(dated, undated)
  end

  defp sort_tasks(rows, sort, dir), do: Records.sort(rows, key(sort), dir)

  defp key("title"), do: & &1.title

  defp key("status") do
    statuses = Enum.map(Labels.choices(:task_status), &elem(&1, 0))
    &Enum.find_index(statuses, fn status -> status == &1.status end)
  end

  defp key("assignee"), do: & &1.assignee_id

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: path(Map.put(socket.assigns.params, "q", q)))}

  def handle_event("filter", params, socket) do
    params =
      socket.assigns.params
      |> Map.put("status", params["status"])
      |> Map.put("mine", if(params["mine"] == "true", do: "true"))

    {:noreply, push_patch(socket, to: path(params))}
  end

  def handle_event("toggle_add", _params, socket),
    do:
      {:noreply,
       assign(socket, adding: !socket.assigns.adding, recovery: nil, form: blank_form(socket))}

  def handle_event("draft", %{"task" => params}, socket) do
    {:noreply, assign(socket, adding: true, form: to_form(params, as: :task))}
  end

  def handle_event("add", %{"task" => params}, socket) do
    input = %{
      title: Records.blank(params["title"]),
      assignee_id: socket.assigns.actor.subject
    }

    case TaskForm.submit(socket, params, input, nil) do
      {:changed, id} ->
        {:noreply, socket |> assign(adding: false, recovery: id || :unavailable) |> load()}

      {:ok, receipt} ->
        message = if receipt.duplicate, do: "Earlier creation confirmed", else: "Task created"

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> assign(adding: false, form: blank_form(socket))
         |> load()}

      {:error, message} ->
        {:noreply,
         socket |> put_flash(:error, message) |> assign(:form, to_form(params, as: :task))}
    end
  end

  def handle_event("complete", %{"id" => id, "status" => status}, socket) do
    case ContractCall.command(socket, "crm.change_task_status", %{task_id: id, status: status}) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, message} -> {:noreply, socket |> put_flash(:error, message) |> load()}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.restore_task", %{task_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Task restored") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("destroy", %{"id" => id}, socket) do
    case ContractCall.command(socket, "crm.destroy_task", %{task_id: id}) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Task deleted for good") |> load()}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp blank_form(socket),
    do:
      to_form(%{"title" => "", "due" => "", "submission" => TaskForm.token(socket, nil)},
        as: :task
      )

  defp path(params) do
    query = params |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
    if query == "", do: ~p"/tasks", else: "/tasks?" <> query
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.crm flash={@flash} palette={@palette} navigation={@navigation} favorites={@favorites}>
      <:title icon="hero-check-circle" count={@count}>
        {if(@trash, do: "Tasks in the trash", else: "Tasks")}
      </:title>
      <:actions>
        <.button
          :if={!@trash && @navigation.can_create?}
          id="add-task"
          phx-click="toggle_add"
          variant="primary"
        >
          <.icon name="hero-plus" /> Create a task
        </.button>
      </:actions>
      <:toolbar>
        <.toolbar id="tasks-toolbar" q={@q} trash={@trash} path={~p"/tasks"} params={@params}>
          <.form for={%{}} id="tasks-filter" phx-change="filter" class="flex items-center gap-3">
            <.input
              type="select"
              name="status"
              value={@status && Atom.to_string(@status)}
              options={[{"Every status", ""} | Labels.options(:task_status)]}
              class="select select-sm h-9"
            />
            <.input type="checkbox" name="mine" value={@mine} label="Mine" />
          </.form>
        </.toolbar>
      </:toolbar>

      <div :if={@recovery} id="task-recovery" role="alert" class="p-4">
        The earlier task was created. Later changes were not saved.
        <span :if={@recovery == :unavailable}>The task is unavailable.</span>
        <.link
          :if={is_binary(@recovery)}
          navigate={~p"/tasks/#{@recovery}"}
          class="text-accent-ink underline"
        >
          Open the original task
        </.link>
      </div>
      <form :if={!@adding && @navigation.can_create?} id="task-form" phx-change="draft" hidden></form>
      <.form_panel :if={@adding} title="New task">
        <.form
          for={@form}
          id="task-form"
          phx-change="draft"
          phx-submit="add"
          class="flex flex-wrap items-end gap-3"
        >
          <div class="min-w-64 flex-1">
            <input type="hidden" name="task[submission]" value={@form[:submission].value} />
            <.input field={@form[:title]} label="Task" />
          </div>
          <.input field={@form[:due]} type="date" label="Due" />
          <div class="flex gap-2 pb-3">
            <.button id="task-form-submit" variant="primary">Create</.button>
            <.button type="button" phx-click="toggle_add">Cancel</.button>
          </div>
        </.form>
      </.form_panel>

      <.empty :if={@count == 0} id="tasks-empty">
        {if(@trash, do: "The trash is empty.", else: "No tasks match.")}
      </.empty>

      <.table
        :if={@count > 0}
        id="tasks"
        container_class="-mx-4 first:-mt-4 border-b border-line-faint md:-mx-6 md:first:-mt-6 [&_td]:h-11"
        rows={@streams.tasks}
        sorting={%{sort: @sort, dir: @dir, path: ~p"/tasks", params: @params}}
        row_click={fn {_id, t} -> JS.navigate(~p"/tasks/#{t.task_id}") end}
      >
        <:col :let={{_id, task}} label="Task" sort="title">
          <span class={[
            "font-medium",
            task.status == :done && "text-fg-tertiary line-through"
          ]}>
            {Records.name(task.title, "Untitled task")}
          </span>
        </:col>
        <:col :let={{_id, task}} label="Status" sort="status">
          <.chip>{Labels.status(task.status)}</.chip>
        </:col>
        <:col :let={{_id, task}} label="Due" sort="due">
          <span
            class="block w-36 whitespace-normal break-words py-2 text-xs tabular-nums md:w-auto"
            data-deadline={Deadline.classify(task, @window)}
          >
            {TaskForm.label(task)}
          </span>
        </:col>
        <:col :let={{_id, task}} label="Assignee" sort="assignee">
          <.member id={task.assignee_id} />
        </:col>
        <:action :let={{_id, task}}>
          <.button
            :if={
              !@trash && task.status != :done && ContractCall.can?(@actor, "crm.change_task_status")
            }
            id={"complete-#{task.task_id}"}
            phx-click="complete"
            phx-value-id={task.task_id}
            phx-value-status="done"
            class="btn btn-sm"
          >
            Done
          </.button>
          <.button
            :if={@trash && ContractCall.can?(@actor, "crm.restore_task")}
            id={"restore-#{task.task_id}"}
            phx-click="restore"
            phx-value-id={task.task_id}
            class="btn btn-sm"
          >
            Restore
          </.button>
          <.button
            :if={@trash && ContractCall.can?(@actor, "crm.destroy_task")}
            id={"destroy-#{task.task_id}"}
            phx-click="destroy"
            phx-value-id={task.task_id}
            data-confirm="Delete this for good? It cannot be restored."
            class="btn btn-sm btn-error btn-soft"
          >
            Delete for good
          </.button>
        </:action>
      </.table>
    </Layouts.crm>
    """
  end
end

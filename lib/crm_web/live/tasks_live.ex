defmodule CrmWeb.TasksLive do
  @moduledoc "A member's task views, matching totals, creation and trash recovery."

  use CrmWeb, :live_view

  alias CrmWeb.{ContractCall, TaskForm}
  alias CrmWeb.Live.{Labels, Records}

  @tabs [
    {"all", "All Tasks", :all_count},
    {"mine", "My Tasks", :mine_count},
    {"unassigned", "Unassigned", :unassigned_count},
    {"overdue", "Overdue", :overdue_count},
    {"done", "Done", :done_count}
  ]
  @groups [
    overdue: "Overdue",
    today: "Today",
    next_seven_days: "Next seven days",
    later: "Later",
    undated: "No due date",
    done: "Done"
  ]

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
    raw = Map.take(params, ~w(q sort dir trash status mine view page page_size))
    safe = Map.filter(raw, fn {_, value} -> is_binary(value) end)
    view = safe["view"] || if(safe["mine"] == "true", do: "mine", else: "all")
    status = Labels.parse(:task_status, safe["status"])
    page = number(safe["page"], 1)
    size = number(safe["page_size"], 25)
    sort = safe["sort"] || "due"
    dir = safe["dir"] || "asc"
    trash = safe["trash"] == "true"
    q = safe["q"] || ""

    valid =
      raw == safe and page in 1..1000 and size in 1..100 and
        view in ~w(all mine unassigned overdue done) and sort in ~w(title status due assignee) and
        dir in ~w(asc desc) and safe["trash"] in [nil, "true", "false"] and
        safe["mine"] in [nil, "true", "false"] and (safe["status"] in [nil, ""] or status != nil) and
        byte_size(q) <= 128 and String.valid?(q) and not String.contains?(q, <<0>>)

    query =
      if valid,
        do: %{
          view: view,
          q: q,
          status: status,
          sort: sort,
          dir: dir,
          in_trash: trash,
          page: page,
          page_size: size
        }

    {:noreply,
     socket
     |> assign(
       trash: trash,
       view: view,
       q: q,
       status: status,
       sort: sort,
       dir: dir,
       params: Map.delete(safe, "page"),
       query: query,
       tabs: @tabs,
       groups: @groups
     )
     |> load()}
  end

  defp number(nil, default), do: default

  defp number(value, _) when byte_size(value) <= 4 do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp number(_, _), do: nil

  defp load(%{assigns: %{query: nil}} = socket), do: display(socket, nil)

  defp load(socket) do
    with {:ok, actor} <- ContractCall.actor(socket),
         {:ok, page} <-
           CrmWeb.RecordQuery.current().read(actor, "crm.page_tasks", socket.assigns.query) do
      display(socket, page)
    else
      _ -> display(socket, nil)
    end
  end

  defp display(socket, page) do
    socket
    |> assign(result: page, count: page && page.total)
    |> stream(:tasks, if(page, do: page.items, else: []), reset: true)
  end

  defp tab(params, view),
    do: params |> Map.drop(~w(mine trash)) |> Map.put("view", view) |> path()

  @impl true
  def handle_event("retry", _, socket), do: {:noreply, load(socket)}

  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: path(Map.put(socket.assigns.params, "q", q)))}

  def handle_event("filter", params, socket) do
    params = Map.merge(socket.assigns.params, Map.take(params, ~w(status page_size)))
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
              aria-label="Task status"
              value={@status && Atom.to_string(@status)}
              options={[{"Every status", ""} | Labels.options(:task_status)]}
              class="select select-sm h-9"
            />
            <label class="flex items-center gap-2 text-sm">
              Per page
              <select name="page_size" class="select select-sm w-20">
                <option
                  :for={
                    size <-
                      Enum.uniq([(@query && @query.page_size) || 25, 10, 25, 50, 100]) |> Enum.sort()
                  }
                  value={size}
                  selected={@query && size == @query.page_size}
                >
                  {size}
                </option>
              </select>
            </label>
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

      <nav aria-label="Task views" class="mb-3 flex flex-wrap gap-1">
        <.link
          :for={{key, label, count} <- @tabs}
          id={"tasks-#{key}"}
          patch={tab(@params, key)}
          aria-current={if !@trash and key == @view, do: "page"}
          class="btn btn-sm btn-ghost aria-[current=page]:bg-surface-3"
        >
          {label} {if @result, do: Map.fetch!(@result, count)}
        </.link>
      </nav>
      <div :if={!@result} id="tasks-error" role="alert" class="flex flex-wrap items-center gap-3">
        {if @query,
          do: "Tasks and counts are unavailable. Check your access and try again.",
          else: "Check the filters, search (up to 128 bytes), page (1–1000) and page size (1–100)."}
        <.button phx-click="retry" id="tasks-retry">Retry</.button>
        <.link patch={~p"/tasks"} class="underline">Reset filters</.link>
      </div>
      <div
        :if={@result}
        id="tasks-summary"
        class="mb-4 flex flex-wrap gap-x-4 gap-y-1 text-sm text-fg-secondary"
      >
        <span :for={{group, label} <- @groups}>{label} {Map.fetch!(@result, :"due_#{group}_count")}</span>
        <span :if={@result.restricted_count > 0}>Restricted {@result.restricted_count}</span>
      </div>
      <.empty :if={@count == 0} id="tasks-empty">
        {if(@trash, do: "The trash is empty.", else: "No tasks match.")}
      </.empty>

      <.table
        :if={@result && @result.items != []}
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
            <.link navigate={~p"/tasks/#{task.task_id}"}>{Records.name(task.title, "Untitled task")}</.link>
          </span>
        </:col>
        <:col :let={{_id, task}} label="Status" sort="status">
          <.chip>{Labels.status(task.status)}</.chip>
        </:col>
        <:col :let={{_id, task}} label="Due" sort="due">
          <span
            class="block w-36 whitespace-normal break-words py-2 text-xs tabular-nums md:w-auto"
            data-deadline={task.due_group}
          >
            {Keyword.fetch!(@groups, task.due_group)} {TaskForm.label(task)}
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
      <section :if={@result && @result.restricted_items != []} id="restricted-tasks" class="my-4">
        <h2 class="font-medium">Restricted assignments</h2>
        <p :for={item <- @result.restricted_items} class="border-b border-line-faint py-3">
          Restricted task · {if item.due_at, do: TaskForm.label(item), else: "No due date"}
        </p>
      </section>
      <div :if={@result} class="my-4">
        <p :if={@count > 0 && @result.items == [] && @result.restricted_items == []}>
          No tasks on this page.
        </p>
        <p :if={@count > 1000 * @result.page_size} role="status">
          Only the first 1,000 pages are available. Choose a larger page size or narrow your filters.
        </p>
        <nav aria-label="Task pages" class="flex flex-wrap items-center gap-3 text-sm">
          <.link :if={@result.page > 1} id="tasks-first" class="underline" patch={path(@params)}>First</.link>
          <.link
            :if={@result.page > 1}
            id="tasks-previous"
            class="btn btn-sm"
            patch={path(Map.put(@params, "page", @result.page - 1))}
          >Previous</.link>
          Page {@result.page} · {@count} total
          <.link
            :if={@result.page < 1000 && @count > @result.page * @result.page_size}
            id="tasks-next"
            class="btn btn-sm"
            patch={path(Map.put(@params, "page", @result.page + 1))}
          >Next</.link>
        </nav>
      </div>
    </Layouts.crm>
    """
  end
end

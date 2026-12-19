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
    raw = Map.take(params, ~w(q sort dir trash status mine view page page_size layout))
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
      raw == safe and safe["layout"] in [nil, "board", "list"] and page in 1..1000 and
        size in 1..100 and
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
       preview_id:
         if(!trash && is_binary(params["preview"]) && params["preview"] != "",
           do: params["preview"]
         ),
       board: safe["layout"] == "board" and not trash,
       current: safe,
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
    case ContractCall.actor(socket) do
      {:ok, actor} ->
        {page, preview} =
          CrmWeb.TaskPreview.load(actor, socket.assigns.query, socket.assigns.preview_id)

        display(socket, page, preview)

      _ ->
        display(socket, nil)
    end
  end

  defp display(socket, page, preview \\ nil) do
    socket
    |> assign(result: page, count: page && page.total, preview: preview)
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

  def handle_event(event, %{"task" => params}, socket)
      when event in ["draft", "add"] and is_map(params) do
    fields = Map.take(params, ~w(title assignee due submission))
    text = Map.filter(fields, fn {_, value} -> is_binary(value) end)

    if text == fields do
      quick_entry(event, fields, socket)
    else
      invalid_entry(socket, text)
    end
  end

  def handle_event(event, _, socket) when event in ["draft", "add"],
    do: invalid_entry(socket, %{})

  def handle_event("move_task", params, socket),
    do: {:noreply, socket |> CrmWeb.TaskMove.perform(params) |> load()}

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

  defp invalid_entry(socket, text) do
    draft = Map.merge(socket.assigns.form.params, text)

    {:noreply,
     socket
     |> assign(adding: true, form: to_form(draft, as: :task))
     |> put_flash(:error, "Check the task fields and try again.")}
  end

  defp quick_entry("draft", params, socket) do
    {:noreply, assign(socket, adding: true, form: to_form(params, as: :task))}
  end

  defp quick_entry("add", params, socket) do
    case submit(socket, params, Map.get(params, "assignee", "me")) do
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

  defp submit(socket, params, choice) when choice in ["me", "unassigned"] do
    TaskForm.submit(
      socket,
      params,
      %{
        title: Records.blank(params["title"]),
        assignee_id: if(choice == "me", do: socket.assigns.actor.subject)
      },
      nil
    )
  end

  defp submit(_, _, _), do: {:error, "Choose Me or Unassigned."}

  defp blank_form(socket),
    do:
      to_form(
        %{
          "title" => "",
          "assignee" => "me",
          "due" => "",
          "submission" => TaskForm.token(socket, nil)
        },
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
          <:trailing>
            <div
              :if={!@trash}
              role="group"
              aria-label="Task layout"
              class="flex rounded-md border border-line-soft"
            >
              <.link
                :for={
                  {key, label, icon} <- [
                    {"list", "List", "hero-list-bullet"},
                    {"board", "Board", "hero-view-columns"}
                  ]
                }
                id={"tasks-layout-#{key}"}
                patch={path(Map.put(@current, "layout", key))}
                aria-current={if @board == (key == "board"), do: "page"}
                class="btn btn-ghost btn-sm aria-[current=page]:bg-fg aria-[current=page]:text-canvas"
              >
                <.icon name={icon} class="size-4" /> {label}
              </.link>
            </div>
          </:trailing>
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
          <.input
            field={@form[:assignee]}
            type="select"
            label="Assignee"
            options={[{"Me", "me"}, {"Unassigned", "unassigned"}]}
          />
          <.input field={@form[:due]} type="date" label="Due" />
          <div class="flex gap-2 pb-3">
            <.button id="task-form-submit" variant="primary">Create</.button>
            <.button id="task-cancel" type="button" phx-click="toggle_add">Cancel</.button>
          </div>
        </.form>
      </.form_panel>

      <div
        id="task-workspace"
        phx-hook=".PreviewFocus"
        data-adding={to_string(@adding)}
        data-selected={if @preview, do: @preview.task.task_id, else: @preview_id && "unavailable"}
        class="flex flex-col-reverse items-stretch gap-3 max-md:[&>aside]:flex-none md:flex-row md:items-start"
      >
        <div class="min-w-0 flex-1">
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
              else:
                "Check the filters, search (up to 128 bytes), page (1–1000) and page size (1–100)."}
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

          <CrmWeb.TaskMove.recovery :if={!@trash && @result} />
          <.board
            :if={@result && @board}
            page={@result}
            current={@current}
            actor={@actor}
            groups={@groups}
          />
          <.table
            :if={@result && !@board && @result.items != []}
            id="tasks"
            container_class="-mx-4 first:-mt-4 border-b border-line-faint md:-mx-6 md:first:-mt-6 [&_td]:h-11"
            rows={@streams.tasks}
            sorting={%{sort: @sort, dir: @dir, path: ~p"/tasks", params: @params}}
            row_click={
              fn {_id, t} ->
                if(@trash,
                  do: JS.navigate(~p"/tasks/#{t.task_id}"),
                  else: JS.patch(path(Map.put(@current, "preview", t.task_id)))
                )
              end
            }
          >
            <:col :let={{_id, task}} label="Task" sort="title">
              <span class={[
                "font-medium",
                task.status == :done && "text-fg-tertiary line-through"
              ]}>
                <.link :if={@trash} navigate={~p"/tasks/#{task.task_id}"}>{Records.name(
                  task.title,
                  "Untitled task"
                )}</.link>
                <.link
                  :if={!@trash}
                  id={"open-task-#{task.task_id}"}
                  data-done={task.status == :done}
                  patch={path(Map.put(@current, "preview", task.task_id))}
                >{Records.name(task.title, "Untitled task")}</.link>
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
              <CrmWeb.TaskMove.actions :if={!@trash} task={task} actor={@actor} scope={:page} />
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
        </div>
        <.preview
          :if={@preview}
          id="task-preview"
          label="Task preview"
          name={Records.name(@preview.task.title, "Untitled task")}
          open={~p"/tasks/#{@preview.task.task_id}"}
          close={path(@current)}
        >
          <:field label="Status">{Labels.status(@preview.task.status)}</:field>
          <:field label="Assignee">
            <.member id={@preview.task.assignee_id} />
            {if !@preview.task.assignee_id, do: "Unassigned"}
          </:field>
          <:field label="Due">
            {Keyword.fetch!(@groups, @preview.task.due_group)} {TaskForm.label(@preview.task)}
          </:field>
          <:section label="Related records">
            <p :if={@preview.targets == []}>No linked records.</p>
            <.link
              :for={{url, name} <- @preview.targets}
              navigate={url}
              class="wrap-anywhere underline"
            >{name}</.link>
            <p :if={nil in @preview.targets}>Some linked records are unavailable.</p>
          </:section>
          <:section label="Note">
            <p class="whitespace-pre-wrap wrap-anywhere">
              {Records.get(@preview.task.body, :markdown) || "No details yet."}
            </p>
          </:section>
          <:section label="Timeline">
            <CrmWeb.Live.RecordTabs.activities
              :if={is_list(@preview.history)}
              rows={@preview.history}
              links={false}
            />
            <p :if={!@preview.history}>History unavailable.</p>
          </:section>
        </.preview>
        <div
          :if={@preview_id && !@preview}
          id="task-preview-error"
          role="alert"
          class="flex items-center gap-2 p-3"
        >
          Task preview unavailable.
          <.link id="preview-close" patch={path(@current)} class="underline">Close</.link>
        </div>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".PreviewFocus">
        export default {
          mounted() {
            this.links = () => [...this.el.querySelectorAll("a[id^='open-task-']")]
            this.selected = this.el.dataset.selected
            this.position = this.links().findIndex(a => a.id === "open-task-" + this.selected)
            if (this.selected && document.activeElement === document.body) this.el.querySelector("#preview-close")?.focus()
            this.adding = this.el.dataset.adding === "true"
            this.startPatch = ({detail}) => {
              if (detail.kind === "patch") this.pendingPreview = new URL(detail.to, location.href).searchParams.get("preview")
            }
            // Stream reset removes list rows before beforeUpdate runs.
            this.track = () => {
              // Even returning to the opener is a new choice after activation.
              this.pendingPreview = null
              const focus = document.activeElement
              this.focusedId = focus.id
              const link = focus.closest("article, tr")?.querySelector("a[id^=open-task-]")
              this.index = this.links().indexOf(link)
              this.title = link?.id
              this.menuId = focus.closest("[data-task-actions]")?.id
            }
            this.track()
            window.addEventListener("phx:page-loading-start", this.startPatch)
            document.addEventListener("focusin", this.track)
          },
          destroyed() {
            window.removeEventListener("phx:page-loading-start", this.startPatch)
            document.removeEventListener("focusin", this.track)
          },
          updated() {
            const selected = this.el.dataset.selected
            const previous = this.selected
            this.selected = selected
            const focus = document.activeElement
            const links = this.links()
            const opening = !this.adding && this.el.dataset.adding === "true"
            this.adding = this.el.dataset.adding === "true"
            if (selected && selected !== previous) {
              this.position = links.findIndex(a => a.id === "open-task-" + selected)
              if (this.pendingPreview === selected) {
                this.el.querySelector("#preview-close")?.focus()
                return
              }
            }
            if (focus.id === "add-task" && opening) {
              document.getElementById("task_title")?.focus()
              return
            }
            if (focus !== document.body) return
            const fallback = this.el.querySelector("#tasks-retry") || document.querySelector("#tasks-toolbar input")
            const control = document.getElementById(this.focusedId)
            let target
            if (this.focusedId === "task-cancel") {
              target = document.getElementById("add-task")
            } else if (["tasks-first", "tasks-next", "tasks-previous"].includes(this.focusedId)) {
              const pager = this.el.querySelector("#tasks-previous, #tasks-next")
              target = control || pager || fallback
            } else if (this.index >= 0) {
              const same = document.getElementById(this.title)
              const menu = this.menuId && same?.closest("article, tr").querySelector("[data-task-actions]")
              const summary = menu && menu.id === this.menuId && menu.querySelector("summary")
              const destination = summary && menu.open && menu.contains(control) &&
                control.matches('button[phx-click="move_task"]:enabled') && control
              const next = links[Math.min(this.index, links.length - 1)]
              target = destination || summary || same || next || fallback
            } else if (!selected && previous) {
              const opener = links.find(a => a.id === "open-task-" + previous)
              const next = links[Math.min(this.position, links.length - 1)]
              target = control || opener || next || fallback
            }
            target?.focus()
          }
        }
      </script>
    </Layouts.crm>
    """
  end

  defp board(assigns) do
    assigns = assign(assigns, :columns, Enum.group_by(assigns.page.items, & &1.status))

    ~H"""
    <div id="task-board" phx-hook="TaskBoard" class="grid min-w-0 gap-4 lg:grid-cols-3">
      <section
        :for={
          {status, name, icon} <- [
            {:todo, "To Do", "hero-minus-circle"},
            {:in_progress, "In Progress", "hero-clock"},
            {:done, "Done", "hero-check-circle"}
          ]
        }
        id={"column-#{status}"}
        data-column={status}
        aria-labelledby={"heading-#{status}"}
        class="min-w-0 rounded-xl border border-line-faint bg-surface-2 p-2 transition-colors data-[over]:border-accent-ink data-[over]:bg-surface-3"
      >
        <h2 id={"heading-#{status}"} class="flex items-center gap-2 px-2 py-3 text-sm font-medium">
          <.icon
            name={icon}
            class={[
              "size-4",
              status == :todo && "text-fg-tertiary",
              status == :in_progress && "text-accent-ink",
              status == :done && "text-success"
            ]}
          />
          {name}
          <span
            class="ml-auto rounded-md bg-surface-1 px-2 py-0.5 text-xs tabular-nums text-fg-secondary"
            title="All matching tasks"
          >
            {Map.fetch!(@page, :"status_#{status}_count")}
          </span>
        </h2>
        <p
          :if={!Map.has_key?(@columns, status)}
          class="rounded-lg border border-dashed border-line-soft px-3 py-6 text-center text-sm text-fg-secondary"
        >
          No cards on this page
        </p>
        <article
          :for={task <- Map.get(@columns, status, [])}
          id={"card-#{task.task_id}"}
          draggable={if Map.get(task, :move), do: "true"}
          class="mb-2 rounded-lg border border-line-soft bg-surface-1 p-3 shadow-sm last:mb-0 hover:border-line-strong aria-grabbed:opacity-50"
        >
          <div class="flex items-start gap-2">
            <.link
              id={"open-task-#{task.task_id}"}
              data-done={task.status == :done}
              patch={path(Map.put(@current, "preview", task.task_id))}
              draggable="false"
              class={[
                "min-w-0 flex-1 text-sm font-medium wrap-anywhere hover:underline",
                status == :done && "text-fg-secondary line-through"
              ]}
            >
              {Records.name(task.title, "Untitled task")}
            </.link>
            <.icon
              :if={Map.get(task, :move)}
              name="hero-bars-2"
              class="size-4 cursor-grab text-fg-tertiary"
            />
          </div>
          <div
            data-deadline={task.due_group}
            class="my-3 flex flex-wrap items-center gap-1 text-xs tabular-nums text-fg-secondary data-[deadline=overdue]:text-error"
          >
            <.icon name="hero-calendar-days" class="size-4" />
            {Keyword.fetch!(@groups, task.due_group)} {TaskForm.label(task)}
          </div>
          <div class="flex flex-wrap items-start justify-between gap-2 border-t border-line-faint pt-2 text-xs">
            <.member id={task.assignee_id} />
            <span :if={!task.assignee_id} class="py-2 text-fg-tertiary">Unassigned</span>
            <CrmWeb.TaskMove.actions task={task} actor={@actor} scope={:page} />
          </div>
        </article>
      </section>
    </div>
    """
  end
end

defmodule CrmWeb.WorkflowLive do
  @moduledoc """
  A workflow: its versions, the draft edited as a trigger and an ordered list of steps (a step
  added, removed, moved up), a version activated or put aside, a run started by hand, and its
  runs with the steps they completed. What a step may call is what `Crm.Workflows.Steps` lists.

  Its flow is drawn as the design canvas's builder draws one: the trigger and the steps as
  connected nodes; the draft's, while there is one, else the active version's, else the latest.
  """

  use CrmWeb, :live_view

  alias Crm.Workflows.Steps
  alias CrmWeb.ContractCall
  alias CrmWeb.Live.{Labels, Records}

  @step_fields ~w(kind capability input condition skip minutes event to subject text)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(:workflow_id, id) |> load()

    if socket.assigns.workflow do
      {:ok,
       socket
       |> assign(:page_title, socket.assigns.workflow.name)
       |> assign(:allowed, Steps.allowed())
       |> assign(:step_form, to_form(%{"kind" => "create_record"}, as: :step))}
    else
      {:ok, socket |> put_flash(:error, "No such workflow") |> push_navigate(to: ~p"/workflows")}
    end
  end

  defp load(socket) do
    id = socket.assigns.workflow_id
    versions = ContractCall.rows(socket, "crm.versions_of_workflow", %{workflow_id: id})
    draft = Enum.find(versions, &(&1.status == "draft"))

    socket
    |> assign(:workflow, ContractCall.row(socket, "crm.find_workflow", %{workflow_id: id}))
    |> assign(:versions, versions)
    |> assign(:draft, draft)
    |> assign(
      :shown,
      draft || Enum.find(versions, &(&1.status == "active")) || List.first(versions)
    )
    |> assign(:steps, if(draft, do: Enum.map(draft.steps, &plain/1), else: []))
    |> assign(:trigger, if(draft, do: plain(draft.trigger), else: %{kind: :manual}))
    |> assign(:runs, ContractCall.rows(socket, "crm.runs_of_workflow", %{workflow_id: id}))
  end

  defp plain(%{__struct__: _} = v),
    do: v |> Map.from_struct() |> Map.reject(fn {_k, v} -> is_nil(v) end)

  defp plain(v), do: v

  @impl true
  def handle_event("new_draft", _params, socket) do
    latest = List.first(socket.assigns.versions)

    command(socket, "crm.draft_version", %{
      workflow_id: socket.assigns.workflow_id,
      trigger: (latest && plain(latest.trigger)) || %{kind: :manual},
      steps: (latest && Enum.map(latest.steps, &plain/1)) || []
    })
  end

  def handle_event("trigger", %{"trigger" => p}, socket),
    do:
      save(
        socket,
        %{
          kind: Labels.parse(:trigger_kind, p["kind"]),
          event: Records.blank(p["event"]),
          cron: Records.blank(p["cron"])
        },
        socket.assigns.steps
      )

  def handle_event("step_kind", %{"step" => p}, socket),
    do: {:noreply, assign(socket, :step_form, to_form(p, as: :step))}

  def handle_event("add_step", %{"step" => p}, socket) do
    step =
      for f <- @step_fields, value = Records.blank(p[f]), into: %{} do
        case f do
          "kind" -> {:kind, Labels.parse(:step_kind, value)}
          n when n in ~w(skip minutes) -> {String.to_existing_atom(n), String.to_integer(value)}
          n -> {String.to_existing_atom(n), value}
        end
      end

    save(socket, socket.assigns.trigger, socket.assigns.steps ++ [step])
  end

  def handle_event("remove_step", %{"index" => i}, socket),
    do:
      save(
        socket,
        socket.assigns.trigger,
        List.delete_at(socket.assigns.steps, String.to_integer(i))
      )

  def handle_event("move_up", %{"index" => i}, socket) do
    i = String.to_integer(i)
    {step, rest} = List.pop_at(socket.assigns.steps, i)
    save(socket, socket.assigns.trigger, List.insert_at(rest, max(i - 1, 0), step))
  end

  def handle_event(action, %{"version" => v}, socket) when action in ~w(activate deactivate) do
    command(socket, "crm.#{action}_workflow", %{version_id: v})
  end

  def handle_event("archive", %{"version" => v}, socket),
    do: command(socket, "crm.archive_version", %{version_id: v})

  def handle_event("run", _params, socket),
    do: command(socket, "crm.trigger_workflow", %{workflow_id: socket.assigns.workflow_id})

  defp save(socket, trigger, steps),
    do:
      command(socket, "crm.edit_version", %{
        version_id: socket.assigns.draft.version_id,
        trigger: trigger,
        steps: steps
      })

  defp command(socket, name, input) do
    case ContractCall.command(socket, name, input) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  defp capabilities(%{allowed: allowed, step_form: form}) do
    case form[:kind].value do
      k when k in ~w(create_record update_record delete_record) -> allowed.command
      "find_records" -> allowed.query
      _none -> []
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :capabilities, capabilities(assigns))

    ~H"""
    <Layouts.crm
      flash={@flash}
      palette={@palette}
      navigation={@navigation}
      favorites={@favorites}
      flush
    >
      <:title icon="hero-bolt" back={~p"/workflows"} parent="Workflows">
        <span id="record-title">{@workflow.name}</span>
      </:title>
      <:actions>
        <.chip :if={@draft}>Draft</.chip>
        <.chip :if={@workflow.active_version_id} id="workflow-active">
          <.status_dot tone={:live} /> Active
        </.chip>
        <.button
          :if={@workflow.active_version_id && ContractCall.can?(@actor, "crm.trigger_workflow")}
          id="run-now"
          phx-click="run"
        >
          <.icon name="hero-play" /> Run now
        </.button>
        <.button
          :if={!@draft && ContractCall.can?(@actor, "crm.draft_version")}
          id="new-draft"
          phx-click="new_draft"
          variant="primary"
        >
          <.icon name="hero-pencil-square" /> New draft
        </.button>
      </:actions>

      <div class="flex flex-wrap border-b border-line-faint">
        <section
          aria-label="Flow"
          class="crm-flow-grid min-w-0 flex-[999_1_560px] overflow-auto bg-canvas px-4 py-8 md:px-6"
        >
          <.empty :if={!@shown} id="flow-empty">No version yet: start a draft.</.empty>
          <div :if={@shown} class="flex flex-col items-center">
            <.flow_node kind="Trigger">
              <:title>{Labels.label(:trigger_kind, trigger(@shown, @draft, @trigger).kind)}</:title>
              {trigger_detail(trigger(@shown, @draft, @trigger))}
            </.flow_node>
            <ol id="steps" class="flex flex-col items-center">
              <li
                :for={{step, i} <- Enum.with_index(steps(@shown, @draft, @steps))}
                id={"step-#{i}"}
                class="flex flex-col items-center"
              >
                <span aria-hidden="true" class="h-6 w-px bg-line-strong" />
                <.flow_node kind={"Step #{i}: #{Labels.label(:step_kind, step.kind)}"}>
                  <:title>{step_title(step)}</:title>
                  <:actions :if={@draft}>
                    <button
                      type="button"
                      phx-click="move_up"
                      phx-value-index={i}
                      class="btn btn-ghost btn-xs btn-square"
                      aria-label="Move up"
                    >
                      <.icon name="hero-arrow-up-micro" class="size-3" />
                    </button>
                    <button
                      id={"remove-step-#{i}"}
                      type="button"
                      phx-click="remove_step"
                      phx-value-index={i}
                      class="btn btn-ghost btn-xs btn-square"
                      aria-label="Remove"
                    >
                      <.icon name="hero-x-mark-micro" class="size-3" />
                    </button>
                  </:actions>
                  <span :if={step[:input]} class="block truncate font-mono text-[12px]">
                    {step[:input]}
                  </span>
                </.flow_node>
              </li>
            </ol>
            <span :if={@draft} aria-hidden="true" class="h-6 w-px bg-line-strong" />
            <a
              :if={@draft}
              href="#step-form"
              class="btn btn-sm border-dashed border-line-strong bg-surface-3"
            >
              <.icon name="hero-plus" /> Add a step
            </a>
          </div>
        </section>

        <aside
          :if={@draft}
          id="editor"
          aria-label="The draft"
          class="flex min-w-0 flex-[1_1_340px] flex-col border-t border-line-soft bg-surface-3 md:max-w-[380px] md:border-t-0 md:border-l"
        >
          <div class="flex flex-col gap-1 border-b border-line-faint p-4">
            <.group_label>Draft</.group_label>
            <h2 class="text-[17px] font-medium">Its trigger and steps</h2>
          </div>
          <.form
            for={%{}}
            id="trigger-form"
            phx-submit="trigger"
            class="flex flex-col border-b border-line-faint p-4"
          >
            <.group_label class="mb-1">Trigger</.group_label>
            <.input
              type="select"
              name="trigger[kind]"
              label="When"
              value={to_string(@trigger.kind)}
              options={Labels.options(:trigger_kind)}
            />
            <.input
              type="text"
              name="trigger[event]"
              label="Event"
              value={@trigger[:event]}
              placeholder="company.added"
            />
            <.input
              type="text"
              name="trigger[cron]"
              label="Schedule"
              value={@trigger[:cron]}
              placeholder="0 9 * * 1"
            />
            <div><.button id="trigger-save">Save the trigger</.button></div>
          </.form>

          <.form
            for={@step_form}
            id="step-form"
            phx-change="step_kind"
            phx-submit="add_step"
            class="flex flex-col p-4"
          >
            <.group_label class="mb-1">Add a step</.group_label>
            <.input
              field={@step_form[:kind]}
              type="select"
              label="Step"
              options={Labels.options(:step_kind)}
            />
            <.input
              :if={@capabilities != []}
              field={@step_form[:capability]}
              type="select"
              label="Calls"
              options={@capabilities}
            />
            <.input
              field={@step_form[:input]}
              label="Input, JSON"
              placeholder={~s({"title": "Call {{trigger.record_id}}"})}
            />
            <.input field={@step_form[:condition]} label="Test" placeholder="{{steps.0.count}} > 0" />
            <.input field={@step_form[:skip]} label="Steps a failed test skips" />
            <.input field={@step_form[:minutes]} label="Minutes" />
            <.input field={@step_form[:event]} label="Waits for" />
            <.input field={@step_form[:to]} label="Email to" />
            <.input field={@step_form[:subject]} label="Subject" />
            <.input field={@step_form[:text]} label="Text" />
            <div><.button id="step-add"><.icon name="hero-plus" /> Add the step</.button></div>
          </.form>
        </aside>
      </div>

      <div class="grid gap-4 p-4 md:p-6 lg:grid-cols-2">
        <section id="versions" class="flex flex-col gap-2">
          <.group_label>Versions <span class="tabular-nums">{length(@versions)}</span></.group_label>
          <.panel>
            <ul>
              <li
                :for={v <- @versions}
                id={"version-#{v.version_id}"}
                class="flex flex-wrap items-center gap-2 border-b border-line-faint px-4 py-2.5 last:border-b-0"
              >
                <span class={[
                  "badge",
                  v.status == "active" && "badge-success"
                ]}>
                  {v.status}
                </span>
                <span class="flex-1">
                  {length(v.steps)} steps
                  <span class="text-[12px] tabular-nums text-fg-tertiary">
                    {Records.at(v.added_at)}
                  </span>
                </span>
                <.button
                  :if={
                    v.status in ["draft", "deactivated"] &&
                      ContractCall.can?(@actor, "crm.activate_workflow")
                  }
                  id={"activate-#{v.version_id}"}
                  phx-click="activate"
                  phx-value-version={v.version_id}
                  class="btn btn-sm"
                >Activate</.button>
                <.button
                  :if={v.status == "active" && ContractCall.can?(@actor, "crm.deactivate_workflow")}
                  id={"deactivate-#{v.version_id}"}
                  phx-click="deactivate"
                  phx-value-version={v.version_id}
                  class="btn btn-sm"
                >Put aside</.button>
                <.button
                  :if={
                    v.status in ["draft", "deactivated"] &&
                      ContractCall.can?(@actor, "crm.archive_version")
                  }
                  phx-click="archive"
                  phx-value-version={v.version_id}
                  class="btn btn-ghost btn-sm"
                >Archive</.button>
              </li>
            </ul>
          </.panel>
        </section>

        <section id="runs" class="flex flex-col gap-2">
          <.group_label>Runs <span class="tabular-nums">{length(@runs)}</span></.group_label>
          <.empty :if={@runs == []} id="runs-empty">No runs yet.</.empty>
          <.panel :if={@runs != []}>
            <article
              :for={run <- @runs}
              id={"run-#{run.run_id}"}
              class="flex flex-col gap-1 border-b border-line-faint px-4 py-2.5 last:border-b-0"
            >
              <p class="flex flex-wrap items-center gap-2">
                <span class={["font-medium", run.failure && "text-error-ink"]}>
                  {Labels.label(:run_status, run.status)}
                </span>
                <.chip>{Labels.label(:trigger_kind, run.trigger)}</.chip>
                <span class="ml-auto text-[12px] tabular-nums text-fg-tertiary">
                  {Records.at(run.started_at)}
                </span>
              </p>
              <p :if={run.failure} class="text-[12px] text-error-ink">{run.failure}</p>
              <ol :if={run.steps != []} class="font-mono text-[12px] text-fg-tertiary">
                <li :for={s <- run.steps}>{s}</li>
              </ol>
            </article>
          </.panel>
        </section>
      </div>
    </Layouts.crm>
    """
  end

  # The flow drawn: the draft's as it is being edited, else the shown version's as stored.
  defp trigger(_shown, draft, trigger) when draft != nil, do: trigger
  defp trigger(shown, _draft, _trigger), do: plain(shown.trigger)

  defp steps(_shown, draft, steps) when draft != nil, do: steps
  defp steps(shown, _draft, _steps), do: Enum.map(shown.steps, &plain/1)

  defp trigger_detail(trigger), do: trigger[:event] || trigger[:cron]

  defp step_title(step),
    do:
      step[:capability] || step[:condition] || step[:event] || step[:subject] ||
        (step[:minutes] && "#{step[:minutes]} minutes") || Labels.label(:step_kind, step.kind)

  attr :kind, :string, required: true
  slot :title, required: true
  slot :actions
  slot :inner_block

  defp flow_node(assigns) do
    ~H"""
    <div class="flex w-72 max-w-full flex-col gap-1.5 rounded-[8px] border border-line-soft bg-surface-3 px-3.5 py-3">
      <div class="flex items-center gap-2">
        <.group_label class="min-w-0 flex-1 truncate">{@kind}</.group_label>
        <div :if={@actions != []} class="flex gap-0.5">{render_slot(@actions)}</div>
      </div>
      <span class="font-medium">{render_slot(@title)}</span>
      <span :if={@inner_block != []} class="min-w-0 text-fg-secondary">
        {render_slot(@inner_block)}
      </span>
    </div>
    """
  end
end

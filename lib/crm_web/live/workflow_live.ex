defmodule CrmWeb.WorkflowLive do
  @moduledoc """
  A workflow: its versions, the draft edited as a trigger and an ordered list of steps (a step
  added, removed, moved up), a version activated or put aside, a run started by hand, and its
  runs with the steps they completed. What a step may call is what `Crm.Workflows.Steps` lists.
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
    <Layouts.crm flash={@flash} current={:workflows} favorites={@favorites}>
      <.record_title eyebrow="Workflow" title={@workflow.name}>
        <:actions>
          <.button
            :if={@workflow.active_version_id && ContractCall.can?(@actor, "crm.trigger_workflow")}
            id="run-now"
            phx-click="run"
          >
            Run now
          </.button>
          <.button
            :if={!@draft && ContractCall.can?(@actor, "crm.draft_version")}
            id="new-draft"
            phx-click="new_draft"
            variant="primary"
          >
            New draft
          </.button>
        </:actions>
      </.record_title>

      <section
        :if={@draft}
        id="editor"
        class="space-y-4 rounded border border-line-faint bg-surface-1 p-4"
      >
        <h2 class="eh-h3">Draft</h2>
        <.form for={%{}} id="trigger-form" phx-submit="trigger" class="flex flex-wrap items-end gap-2">
          <.input
            type="select"
            name="trigger[kind]"
            label="Trigger"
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
          <.button id="trigger-save">Save the trigger</.button>
        </.form>

        <ol id="steps" class="space-y-2">
          <li
            :for={{step, i} <- Enum.with_index(@steps)}
            id={"step-#{i}"}
            class="flex items-center gap-2 rounded border border-line-faint px-3 py-2"
          >
            <span class="eh-caption text-fg-tertiary">{i}</span>
            <span class="eh-body flex-1">
              {Labels.label(:step_kind, step.kind)} {step[:capability]} {step[:condition]} {step[
                :event
              ]}
              <span :if={step[:input]} class="eh-record">{step[:input]}</span>
            </span>
            <button
              type="button"
              phx-click="move_up"
              phx-value-index={i}
              class="btn btn-ghost btn-xs"
              aria-label="Move up"
            >
              <.icon name="hero-arrow-up-micro" class="size-3" />
            </button>
            <button
              id={"remove-step-#{i}"}
              type="button"
              phx-click="remove_step"
              phx-value-index={i}
              class="btn btn-ghost btn-xs"
              aria-label="Remove"
            >
              <.icon name="hero-x-mark-micro" class="size-3" />
            </button>
          </li>
        </ol>

        <.form
          for={@step_form}
          id="step-form"
          phx-change="step_kind"
          phx-submit="add_step"
          class="grid gap-2 sm:grid-cols-3"
        >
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
          <div class="sm:col-span-3"><.button id="step-add">Add the step</.button></div>
        </.form>
      </section>

      <section id="versions" class="space-y-2">
        <h2 class="eh-h3">Versions</h2>
        <ul class="divide-y divide-line-faint">
          <li
            :for={v <- @versions}
            id={"version-#{v.version_id}"}
            class="flex items-center gap-2 py-2"
          >
            <span class="badge">{v.status}</span>
            <span class="eh-body flex-1">{length(v.steps)} steps · {Records.at(v.added_at)}</span>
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
      </section>

      <section id="runs" class="space-y-2">
        <h2 class="eh-h3">Runs</h2>
        <.empty :if={@runs == []} id="runs-empty">No runs yet.</.empty>
        <article
          :for={run <- @runs}
          id={"run-#{run.run_id}"}
          class="rounded border border-line-faint p-3"
        >
          <p class="eh-body">
            {Labels.label(:run_status, run.status)} · {Labels.label(:trigger_kind, run.trigger)} · {Records.at(
              run.started_at
            )}
          </p>
          <p :if={run.failure} class="eh-caption text-error">{run.failure}</p>
          <ol class="eh-caption text-fg-tertiary">
            <li :for={s <- run.steps}>{s}</li>
          </ol>
        </article>
      </section>
    </Layouts.crm>
    """
  end
end

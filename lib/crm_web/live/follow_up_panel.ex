defmodule CrmWeb.FollowUpPanel do
  @moduledoc "The active opportunity preview owns the target and both submission keys."
  use CrmWeb, :html
  import Phoenix.LiveView, only: [push_event: 3]
  alias CrmWeb.{ContractCall, FollowUp, RecordSubmission, TaskForm}
  alias CrmWeb.Live.{Labels, Records}

  @spec preview(EhosContract.Actor.t(), String.t(), map() | nil) :: map() | nil
  def preview(%{subject: subject} = actor, id, %{id: id, follow_up: %{subject: subject} = panel}),
    do: refresh(actor, panel, panel.message)

  def preview(actor, id, _), do: open(actor, id)

  defp open(actor, id, token \\ nil) do
    target = %{kind: :opportunity, id: id}

    if FollowUp.active?(actor, id) do
      scope = :crypto.hash(:sha256, actor.subject) |> Base.url_encode64(padding: false)

      %{
        target: target,
        subject: actor.subject,
        draft: %{},
        operation: "follow-up:#{scope}:#{id}",
        submission: RecordSubmission.open(actor, :follow_up, target, token),
        tasks: FollowUp.tasks(actor, id),
        message: nil
      }
    end
  end

  @spec handle(String.t(), map(), Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def handle(event, params, %{assigns: %{preview: %{follow_up: %{} = panel} = preview}} = socket) do
    case ContractCall.actor(socket) do
      {:ok, actor} when actor.subject == socket.assigns.actor.subject ->
        run(socket, actor, preview, panel, event, params)

      _ ->
        assign(socket, preview: nil)
    end
  end

  def handle(_, _, socket), do: socket

  defp run(socket, actor, preview, _panel, "recover-follow-up", %{"submission" => token}) do
    recovered = open(actor, preview.id, token)

    if recovered && recovered.submission.recovered?,
      do: put_panel(socket, preview, recovered),
      else: socket
  end

  defp run(
         socket,
         actor,
         preview,
         %{submission: %{token: token}} = panel,
         event,
         %{"submission" => token} = params
       ) do
    input = if event == "retry-follow-up", do: :retry, else: params

    socket = Phoenix.LiveView.clear_flash(socket)

    result =
      RecordSubmission.submit(socket.assigns.session, :follow_up, panel.target, token, input)

    finish(socket, actor, preview, %{panel | draft: draft(input)}, result)
  end

  defp run(socket, _, _, _, _, _), do: socket

  defp draft(:retry), do: %{}

  defp draft(params) do
    for key <- ~w(title assignee due),
        value = params[key],
        is_binary(value),
        into: %{},
        do: {key, value}
  end

  defp finish(socket, actor, preview, panel, {:ok, receipt}) do
    message = if receipt.duplicate, do: "Earlier follow-up confirmed.", else: "Follow-up linked."

    socket
    |> remember(panel, nil)
    |> put_panel(preview, open(actor, preview.id))
    |> Phoenix.LiveView.put_flash(:info, message)
  end

  defp finish(socket, actor, preview, panel, {:error, {:unlinked, pending, message}}) do
    socket
    |> remember(panel, pending.token)
    |> put_panel(preview, refresh(actor, %{panel | submission: pending, draft: %{}}, message))
  end

  defp finish(socket, actor, preview, panel, {:error, :removed}) do
    socket
    |> remember(panel, nil)
    |> put_panel(preview, open(actor, preview.id))
    |> Phoenix.LiveView.put_flash(
      :error,
      "The earlier link was removed. It has not been restored."
    )
  end

  defp finish(socket, actor, preview, panel, {:error, message}) do
    socket =
      if panel.submission.recovered? or panel.submission.created_id,
        do: socket,
        else: remember(socket, panel, nil)

    put_panel(socket, preview, refresh(actor, panel, message))
  end

  defp refresh(actor, panel, message) do
    if FollowUp.active?(actor, panel.target.id),
      do: %{panel | tasks: FollowUp.tasks(actor, panel.target.id), message: message}
  end

  defp remember(socket, panel, pending) do
    push_event(socket, "record-submission", %{
      operation: panel.operation,
      previous: panel.submission.token,
      pending: pending
    })
  end

  defp put_panel(socket, preview, panel),
    do: assign(socket, preview: %{preview | follow_up: panel})

  attr :panel, :map, required: true
  attr :name, :string, required: true
  attr :actor, :any, required: true

  @spec panel(map()) :: Phoenix.LiveView.Rendered.t()
  def panel(assigns) do
    ~H"""
    <section id="follow-up" class="mt-4 space-y-3 break-words">
      <h3 class="font-semibold">
        Follow-up for
        <.link navigate={~p"/opportunities/#{@panel.target.id}"} class="underline break-all">{@name}</.link>
      </h3>
      <p class="text-xs text-fg-tertiary break-all">Opportunity ID · {@panel.target.id}</p>
      <p :if={@panel.message} role="alert">{@panel.message}</p>
      <div
        id={"follow-up-recovery-#{@panel.target.id}"}
        phx-hook=".FollowUpRecovery"
        data-operation={@panel.operation}
      >
        <%= cond do %>
          <% @panel.submission.created_id -> %>
            <p>
              <.link navigate={~p"/tasks/#{@panel.submission.created_id}"} class="underline">Open original task</.link>
              · Link unconfirmed
            </p>
            <button
              :if={ContractCall.can?(@actor, "crm.link_task")}
              type="button"
              class="btn btn-sm"
              id="retry-follow-up"
              phx-click="retry-follow-up"
              phx-value-submission={@panel.submission.token}
            >Retry link only</button>
          <% ContractCall.can?(@actor, "crm.create_task") and ContractCall.can?(@actor, "crm.link_task") -> %>
            <p :if={@panel.submission.recovered?} role="status">
              Submission unconfirmed. Retry with the original details. Changes won’t update an earlier task.
            </p>
            <div id={"follow-up-inputs-#{:erlang.phash2(@panel.submission.token)}"}>
              <form
                id="follow-up-form"
                phx-submit="create-follow-up"
                data-record-submission={@panel.operation}
                class="flex flex-wrap items-end gap-3"
              >
                <input type="hidden" name="submission" value={@panel.submission.token} />
                <label class="min-w-0 grow">Task<input
                  name="title"
                  class="input block w-full"
                  value={@panel.draft["title"]}
                /></label>
                <label>Assignee<select name="assignee" class="select block" required>
                  <option value="">Choose assignee</option><option
                    value="me"
                    selected={@panel.draft["assignee"] == "me"}
                  >
                    Me
                  </option>
                </select></label>
                <label>Deadline<input
                  name="due"
                  class="input block"
                  type="date"
                  value={@panel.draft["due"]}
                  required
                /></label>
                <button class="btn btn-primary" type="submit">{if @panel.submission.recovered?,
                  do: "Retry submission",
                  else: "Add follow-up"}</button>
              </form>
            </div>
          <% @panel.submission.recovered? -> %>
            <p>Submission unconfirmed. Check Tasks before starting again.</p>
          <% true -> %>
        <% end %>
      </div>
      <%= case @panel.tasks do %>
        <% {:ok, tasks} -> %>
          <ul>
            <li
              :for={task <- tasks}
              id={"follow-up-#{task.task_id}"}
              class="flex flex-wrap gap-3 py-2 break-all"
            >
              <.link navigate={~p"/tasks/#{task.task_id}"} class="underline">{Records.name(
                Records.blank(task.title),
                "Untitled task"
              )}</.link>
              <span>{Labels.status(task.status)}</span>
              <span>{task.assignee_id || "Unassigned"}</span>
              <span>{if task.due_at, do: TaskForm.label(task), else: "No deadline"}</span>
            </li>
          </ul>
        <% _ -> %>
          <p role="alert">Tasks couldn’t load.</p>
      <% end %>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".FollowUpRecovery">
        export default {
          mounted() {
            const submission = sessionStorage.getItem(`crm:submission:${this.el.dataset.operation}:${location.pathname}`)
            if (submission) {
              this.el.inert = true
              this.pushEvent("recover-follow-up", {submission}, () => { this.el.inert = false })
            }
          }
        }
      </script>
    </section>
    """
  end
end

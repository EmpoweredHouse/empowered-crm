defmodule CrmWeb.TaskMove do
  @moduledoc "Explicit task actions. The encrypted submission keeps the displayed marker and key across reconnects."
  use CrmWeb, :html
  import Phoenix.LiveView, only: [put_flash: 3, push_event: 3, clear_flash: 1]
  alias CrmWeb.{ContractCall, Endpoint, RecordQuery}

  @salt "task move v1"
  @command "crm.change_task_status"
  @labels [todo: "To Do", in_progress: "In Progress", done: "Done"]

  @spec perform(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def perform(socket, params) do
    token = params["submission"]
    socket = clear_flash(socket)

    result =
      with true <- is_binary(token),
           {:ok, actor} <- ContractCall.actor(socket),
           subject = actor.subject,
           {:ok, {^subject, scope, input, key}} <-
             Phoenix.Token.decrypt(Endpoint, @salt, token, max_age: 86_400),
           true <- Map.get(params, "id", input.task_id) == input.task_id,
           true <- params["status"] == to_string(input.status),
           true <- visible?(socket.assigns, scope, input.task_id, actor, key) do
        ContractCall.command(actor, @command, input, key)
      end

    socket |> push_event("task-move-result", %{submission: token}) |> outcome(result)
  end

  defp outcome(socket, {:ok, %{duplicate: true}}),
    do: put_flash(socket, :info, "Earlier status change confirmed.")

  defp outcome(socket, {:ok, %{duplicate: false}}),
    do: put_flash(socket, :info, "Status changed.")

  defp outcome(socket, {:error, message}) when is_binary(message),
    do: put_flash(socket, :error, message)

  defp outcome(socket, _),
    do: put_flash(socket, :error, "This move is unavailable. Review the current task.")

  defp visible?(%{result: %{items: rows}, trash: false}, :page, id, actor, key) do
    Crm.Authorizer.task_page?(actor) and
      (Enum.any?(rows, &(&1.task_id == id and is_map(Map.get(&1, :move)))) or
         Crm.Tasks.StatusHistory.accepted?(actor, key)) and readable?(actor, id)
  end

  defp visible?(%{task_id: id}, :detail, id, actor, _), do: readable?(actor, id)

  defp visible?(%{tab: "tasks", tab_record: %{id: record}}, {:record, record}, id, actor, _) do
    case RecordQuery.current().read(actor, "crm.tasks_of_record", %{record_id: record}) do
      {:ok, rows} -> Enum.any?(rows, &(&1.task_id == id and is_map(Map.get(&1, :move))))
      _ -> false
    end
  end

  defp visible?(_, _, _, _, _), do: false

  defp readable?(actor, id) do
    match?(
      {:ok, %{task_id: ^id, move: %{}, deleted_at: nil}},
      RecordQuery.current().read(actor, "crm.find_task", %{task_id: id})
    )
  end

  attr :task, :map, required: true
  attr :actor, :any, required: true
  attr :scope, :any, required: true

  @spec actions(map()) :: Phoenix.LiveView.Rendered.t()
  def actions(assigns) do
    assigns = assign(assigns, move: Map.get(assigns.task, :move), labels: @labels)

    ~H"""
    <details
      :if={@move}
      id={"moves-#{@task.task_id}"}
      class="group w-fit text-sm"
      data-task-actions
      phx-mounted={if @scope == :page, do: JS.ignore_attributes("open")}
    >
      <summary class="btn btn-ghost btn-sm list-none" aria-label={"Move #{@task.title || "task"}"}>
        Move <.icon name="hero-chevron-down" class="size-3.5 group-open:rotate-180" />
      </summary>
      <div class="mt-1 flex flex-col gap-1 rounded-lg border border-line-soft bg-surface-1 p-1 shadow-sm">
        <button
          :for={status <- destinations(@move)}
          type="button"
          class="btn btn-sm btn-ghost justify-start whitespace-nowrap"
          id={
            if status == :done,
              do: "complete-#{@task.task_id}",
              else: "move-#{@task.task_id}-#{status}"
          }
          phx-click="move_task"
          phx-value-status={status}
          phx-value-submission={token(@actor, @scope, @task, status)}
        >
          {if @task.status == :done, do: "Reopen to "}{Keyword.fetch!(@labels, status)}
        </button>
      </div>
    </details>
    """
  end

  defp destinations(%{progress: :done, last_open_status: prior}), do: [prior || :todo]
  defp destinations(%{progress: current}), do: Keyword.keys(@labels) -- [current]

  defp token(actor, scope, task, status) do
    input = %{
      task_id: task.task_id,
      status: status,
      expected_status_event_id: task.move.status_event_id
    }

    Phoenix.Token.encrypt(Endpoint, @salt, {actor.subject, scope, input, Ecto.UUID.generate()})
  end

  @spec recovery(map()) :: Phoenix.LiveView.Rendered.t()
  def recovery(assigns) do
    ~H"""
    <div
      id="task-move-recovery"
      phx-hook="TaskMove"
      phx-update="ignore"
      hidden
      role="status"
      class="my-2 rounded-lg border border-line-soft p-3 text-sm"
    >
      The last status change is unconfirmed.
      <button type="button" class="btn btn-sm" data-retry>Retry original move</button>
      <button type="button" class="btn btn-sm btn-ghost" data-dismiss>Dismiss</button>
    </div>
    """
  end
end

defmodule CrmWeb.TaskForm do
  @moduledoc "Task form deadlines and the submission identity retained across reconnects."

  alias Crm.Contracts.Tasks.Events.{Created, Edited}
  alias Crm.Tasks.Deadline
  alias CrmWeb.ContractCall

  @salt "task form v1"
  @invalid "Enter a date (YYYY-MM-DD) or an exact time with a UTC offset."

  @spec token(Phoenix.LiveView.Socket.t(), String.t() | nil) :: String.t()
  def token(socket, id) do
    Phoenix.Token.encrypt(socket, @salt, {socket.assigns.actor.subject, id, Ecto.UUID.generate()})
  end

  @spec submit(Phoenix.LiveView.Socket.t(), map(), map(), map() | nil) ::
          {:ok, EhosContract.Receipt.t()} | {:changed, String.t() | nil} | {:error, String.t()}
  def submit(socket, params, fields, task) do
    subject = socket.assigns.actor.subject
    id = task && task.task_id
    name = if task, do: "crm.edit_task", else: "crm.create_task"

    with {:ok, deadline} <- deadline(params, task),
         {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket),
         token when is_binary(token) <- params["submission"],
         {:ok, {^subject, ^id, key}} <- Phoenix.Token.decrypt(socket, @salt, token),
         input = Map.merge(fields, deadline),
         {text, data} = Map.split(input, [:title, :body]),
         {:ok, receipt} <-
           ContractCall.form_command(actor, name, ContractCall.encode(text), data, key) do
      if changed?(receipt, input) do
        {:changed, available_id(actor, receipt.identity.task_id)}
      else
        {:ok, receipt}
      end
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _ -> {:error, "This task form is no longer available."}
    end
  end

  # Compare against what this key wrote, even if another member has since edited the task.
  @spec changed?(EhosContract.Receipt.t(), map()) :: boolean()
  def changed?(%{duplicate: false}, _input), do: false

  def changed?(%{identity: %{task_id: id}, events: [%Created{task_id: id} = event]}, input) do
    Map.has_key?(input, :task_id) or event.status != (input[:status] || :todo) or
      event.assignee_id != input[:assignee_id] or fields_changed?(event, input)
  end

  def changed?(
        %{identity: %{task_id: id}, events: [%Edited{task_id: id} = event]},
        %{task_id: id} = input
      ),
      do: fields_changed?(event, input)

  def changed?(_, _), do: true

  defp fields_changed?(event, input) do
    event.title != input[:title] or event.due_kind != input[:due_kind] or
      ContractCall.encode(event.body) != ContractCall.encode(input[:body]) or
      not same_time?(event.due_at, input[:due_at])
  end

  defp same_time?(nil, nil), do: true
  defp same_time?(%DateTime{} = a, %DateTime{} = b), do: DateTime.compare(a, b) == :eq
  defp same_time?(_, _), do: false

  defp available_id(actor, id) do
    case ContractCall.row(actor, "crm.find_task", %{task_id: id}) do
      %{deleted_at: nil, task_id: ^id} -> id
      _ -> nil
    end
  end

  @spec value(map()) :: String.t()
  def value(%{due_at: nil}), do: ""
  def value(%{due_kind: :calendar_day, due_at: at}), do: Date.to_iso8601(DateTime.to_date(at))
  def value(%{due_at: at}), do: DateTime.to_iso8601(at)

  @spec label(map()) :: String.t()
  def label(task) do
    if Deadline.ambiguous?(task),
      do: value(task) <> " · Unconfirmed date, treated as an exact time",
      else: value(task)
  end

  @spec deadline(map(), map() | nil) :: {:ok, map()} | {:error, String.t()}
  def deadline(params, task) do
    original =
      if task, do: Map.take(task, [:due_at, :due_kind]), else: %{due_at: nil, due_kind: nil}

    due = Map.get(params, "due", value(original))
    if due == value(original), do: {:ok, original}, else: parse(due)
  end

  defp parse(""), do: {:ok, %{due_at: nil, due_kind: nil}}

  defp parse(<<_::binary-size(10)>> = text) do
    case Date.from_iso8601(text) do
      {:ok, day} -> {:ok, %{due_at: DateTime.new!(day, ~T[00:00:00]), due_kind: :calendar_day}}
      _ -> {:error, @invalid}
    end
  end

  defp parse(text) when is_binary(text) do
    with true <-
           Regex.match?(
             ~r/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:Z|[+-]\d\d:\d\d)\z/,
             text
           ),
         {:ok, at, _} <- DateTime.from_iso8601(text) do
      {:ok, %{due_at: at, due_kind: :instant}}
    else
      _ -> {:error, @invalid}
    end
  end

  defp parse(_), do: {:error, @invalid}
end

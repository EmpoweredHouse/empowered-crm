defmodule CrmWeb.TaskForm do
  @moduledoc "Task form deadlines and the submission identity retained across reconnects."

  alias Crm.Tasks.Deadline
  alias CrmWeb.ContractCall

  @salt "task form v1"
  @invalid "Enter a date (YYYY-MM-DD) or an exact time with a UTC offset."

  @spec token(Phoenix.LiveView.Socket.t(), String.t() | nil) :: String.t()
  def token(socket, id) do
    Phoenix.Token.encrypt(socket, @salt, {socket.assigns.actor.subject, id, Ecto.UUID.generate()})
  end

  @spec submit(Phoenix.LiveView.Socket.t(), map(), map(), map() | nil) ::
          {:ok, EhosContract.Receipt.t()} | {:error, String.t()}
  def submit(socket, params, fields, task) do
    subject = socket.assigns.actor.subject
    id = task && task.task_id
    name = if task, do: "crm.edit_task", else: "crm.create_task"

    with {:ok, deadline} <- deadline(params, task),
         {:ok, %{subject: ^subject} = actor} <- ContractCall.actor(socket),
         token when is_binary(token) <- params["submission"],
         {:ok, {^subject, ^id, key}} <- Phoenix.Token.decrypt(socket, @salt, token) do
      ContractCall.command(actor, name, Map.merge(fields, deadline), key)
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _ -> {:error, "This task form is no longer available."}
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

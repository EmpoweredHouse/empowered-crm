defmodule CrmWeb.RecordQuery do
  @moduledoc "The contract query behind a record panel, after the page refreshes its actor."

  @doc "Reads the panel as the given member, returning its rows or the engine's refusal."
  @callback read(%EhosContract.Actor{}, String.t(), map()) ::
              {:ok, term()} | {:error, term()}

  @implementation Application.compile_env!(:crm, __MODULE__)
  @spec current() :: module()
  def current, do: @implementation
end

defmodule CrmWeb.RecordQueryImpl do
  @moduledoc "Reads a record panel through the contract engine."
  @behaviour CrmWeb.RecordQuery

  alias Crm.Attachments.Visibility
  alias Crm.Calendar.MeetingsOfRecord
  alias Crm.Communication
  alias Crm.Tasks.{Deadline, StatusHistory}
  alias CrmWeb.ContractCall

  @impl true
  def read(actor, "crm.meetings_of_record" = name, params) do
    Communication.snapshot(fn ->
      with {:ok, meetings} <- ContractCall.query_result(actor, name, params) do
        access = MeetingsOfRecord.access(Enum.map(meetings, & &1.calendar_event_id), actor)

        {:ok,
         Enum.map(
           meetings,
           &Map.put(&1, :files_allowed?, access[&1.calendar_event_id] == :everything)
         )}
      end
    end)
  end

  def read(actor, "crm.attachments_of_record" = name, %{target: target, parent: parent} = params) do
    Communication.snapshot(fn ->
      with {:ok, title} <- panel_title(actor, target, parent),
           {:ok, files} <-
             ContractCall.query_result(actor, name, Map.take(params, [:record_id, :in_trash])) do
        {:ok, %{title: title, files: Visibility.on_target(files, target)}}
      end
    end)
  end

  def read(actor, name, params)
      when name in ~w(crm.page_tasks crm.tasks_of_record crm.find_task) do
    Crm.ReadModels.consistent(fn ->
      with {:ok, result} <- ContractCall.query_result(actor, name, params) do
        {:ok, prepare(result, actor, params)}
      end
    end)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :unavailable}
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def read(actor, name, params), do: ContractCall.query_result(actor, name, params)

  # Page items already use the query's clock. Detail and record tabs need one
  # equivalent window for all their rows, including a task just reopened.
  defp prepare(nil, _, _), do: nil

  defp prepare(%{items: rows} = page, actor, _),
    do: %{page | items: StatusHistory.decorate(rows, actor)}

  defp prepare(rows, actor, %{record_id: id}), do: task_rows(rows, actor, {:record, id})
  defp prepare(row, actor, _), do: hd(task_rows([row], actor, :detail))

  defp task_rows(rows, actor, scope) do
    window = Deadline.window(EhosContract.Clock.now())

    rows
    |> StatusHistory.decorate(actor)
    |> Enum.map(fn row ->
      Map.merge(row, %{move_scope: scope, due_group: Deadline.classify(row, window)})
    end)
  end

  # A cached button is no authority to open, retry or act on a meeting panel.
  defp panel_title(actor, {:calendar_event_id, id}, parent) do
    with {:ok, meetings} <- read(actor, "crm.meetings_of_record", %{record_id: parent}),
         %{files_allowed?: true} = meeting <- Enum.find(meetings, &(&1.calendar_event_id == id)) do
      {:ok, "Files of #{meeting.title || "the meeting"}"}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp panel_title(_, _, _), do: {:ok, "Files"}
end

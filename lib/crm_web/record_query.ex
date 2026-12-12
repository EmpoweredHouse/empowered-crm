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

  def read(actor, name, params), do: ContractCall.query_result(actor, name, params)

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

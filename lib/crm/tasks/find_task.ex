defmodule Crm.Tasks.FindTask do
  @moduledoc "One task, in the trash or not."

  use Crm.Contracts.Tasks, query: :find_task

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Tasks.TasksTable

  @impl true
  def find_task(%FindTask{task_id: id}, _ctx),
    do: ReadModels.row(TasksTable.table(), from(r in "tasks", where: r.task_id == ^id), Row)
end

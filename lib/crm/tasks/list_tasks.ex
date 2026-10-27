defmodule Crm.Tasks.ListTasks do
  @moduledoc """
  Every task, soonest due first, in any status or one: the active ones, or those in the trash.
  """

  use Crm.Contracts.Tasks, query: :list_tasks

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Tasks.TasksTable

  @impl true
  def list_tasks(%ListTasks{status: status, in_trash: in_trash}, _ctx) do
    deleted = in_trash == true

    query =
      from(r in "tasks",
        where: r.deleted == ^deleted,
        order_by: [asc_nulls_last: r.due_at, asc: r.task_id]
      )

    query = if status, do: where(query, [r], r.status == ^Atom.to_string(status)), else: query
    ReadModels.rows(TasksTable.table(), query, Row)
  end
end

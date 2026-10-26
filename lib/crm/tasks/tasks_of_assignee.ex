defmodule Crm.Tasks.TasksOfAssignee do
  @moduledoc "A member's tasks, soonest due first, in any status or one; none in the trash."

  use Crm.Contracts.Tasks, query: :tasks_of_assignee

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Tasks.TasksTable

  @impl true
  def tasks_of_assignee(%TasksOfAssignee{assignee_id: assignee, status: status}, _ctx) do
    query =
      from(r in "tasks",
        where: not r.deleted and r.assignee_id == ^assignee,
        order_by: [asc_nulls_last: r.due_at, asc: r.task_id]
      )

    query = if status, do: where(query, [r], r.status == ^Atom.to_string(status)), else: query
    ReadModels.rows(TasksTable.table(), query, Row)
  end
end

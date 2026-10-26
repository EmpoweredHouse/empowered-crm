defmodule Crm.Tasks.TasksOfRecord do
  @moduledoc "The tasks linked to a company, a person or an opportunity, soonest due first; none in the trash."

  use Crm.Contracts.Tasks, query: :tasks_of_record

  import Ecto.Query

  alias Crm.ReadModels
  alias Crm.Tasks.TasksTable

  @impl true
  def tasks_of_record(%TasksOfRecord{record_id: id}, _ctx) do
    ReadModels.rows(
      TasksTable.table(),
      from(r in "tasks",
        where: not r.deleted and fragment("? = ANY(?)", ^id, r.record_ids),
        order_by: [asc_nulls_last: r.due_at, asc: r.task_id]
      ),
      Row
    )
  end
end

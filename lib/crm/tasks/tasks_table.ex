defmodule Crm.Tasks.TasksTable do
  @moduledoc """
  The read model `tasks`: one row per task, with the records it is linked to, as Twenty's task
  and taskTarget tables hold them together.
  """

  use Crm.Contracts.Tasks, read_model: :tasks

  import Ecto.Query

  alias Crm.{Links, ReadModels}

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Tasks,
      read_model: :tasks,
      table: "tasks",
      key: :task_id,
      columns: &columns/1
    }

  @spec soonest(Ecto.Query.t()) :: Ecto.Query.t()
  def soonest(query) do
    order_by(query, [r],
      asc_nulls_last:
        fragment(
          """
          CASE WHEN ?->>'due_kind' = 'calendar_day'
            THEN ((?::date + 1)::timestamp AT TIME ZONE 'Europe/Warsaw') AT TIME ZONE 'UTC'
            ELSE ? END
          """,
          r.data,
          r.due_at,
          r.due_at
        ),
      asc: r.task_id
    )
  end

  defp columns(row),
    do: %{
      record_ids: Links.ids(row),
      assignee_id: row.assignee_id,
      status: Atom.to_string(row.status),
      due_at: row.due_at,
      deleted: row.deleted_at != nil
    }

  @impl true
  def created(%Created{} = event) do
    at = ReadModels.at(event)

    ReadModels.put(
      table(),
      ReadModels.take(event, [:task_id, :title, :body, :due_kind, :due_at, :status, :assignee_id])
      |> Map.merge(Links.none())
      |> Map.merge(%{added_at: at, changed_at: at, deleted_at: nil})
    )
  end

  @impl true
  def edited(%Edited{} = event),
    do: change(event, &Map.merge(&1, ReadModels.take(event, [:title, :body, :due_kind, :due_at])))

  @impl true
  def status_changed(%StatusChanged{} = event), do: change(event, &%{&1 | status: event.status})

  @impl true
  def assigned(%Assigned{} = event), do: change(event, &%{&1 | assignee_id: event.assignee_id})

  @impl true
  def linked(%Linked{} = event), do: change(event, &Links.change(&1, event, :add))

  @impl true
  def unlinked(%Unlinked{} = event), do: change(event, &Links.change(&1, event, :remove))

  @impl true
  def deleted(%Deleted{} = event), do: change(event, &%{&1 | deleted_at: ReadModels.at(event)})

  @impl true
  def restored(%Restored{} = event), do: change(event, &%{&1 | deleted_at: nil})

  @impl true
  def destroyed(%Destroyed{} = event), do: ReadModels.delete(table(), event.task_id)

  # A destroyed record is no longer among those a task is linked to.
  @impl true
  def company_destroyed(event), do: forget_record(:company_ids, event.company_id)
  @impl true
  def person_destroyed(event), do: forget_record(:person_ids, event.person_id)
  @impl true
  def opportunity_destroyed(event), do: forget_record(:opportunity_ids, event.opportunity_id)

  defp forget_record(list, id) do
    ReadModels.update_all(
      table(),
      from(r in "tasks", where: fragment("? = ANY(?)", ^id, r.record_ids)),
      &Map.update!(&1, list, fn ids -> ids -- [id] end)
    )
  end

  @impl true
  def reset, do: ReadModels.reset(table())

  defp change(event, fun) do
    ReadModels.update(table(), event.task_id, fn row ->
      row |> fun.() |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

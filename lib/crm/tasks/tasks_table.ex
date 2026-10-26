defmodule Crm.Tasks.TasksTable do
  @moduledoc """
  The read model `tasks`: one row per task, with the records it is linked to, as Twenty's task
  and taskTarget tables hold them together.
  """

  use Crm.Contracts.Tasks, read_model: :tasks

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
      ReadModels.take(event, [:task_id, :title, :body, :due_at, :status, :assignee_id])
      |> Map.merge(Links.none())
      |> Map.merge(%{added_at: at, changed_at: at, deleted_at: nil})
    )
  end

  @impl true
  def edited(%Edited{} = event),
    do: change(event, &Map.merge(&1, ReadModels.take(event, [:title, :body, :due_at])))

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
  def reset, do: ReadModels.reset(table())

  defp change(event, fun) do
    ReadModels.update(table(), event.task_id, fn row ->
      row |> fun.() |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

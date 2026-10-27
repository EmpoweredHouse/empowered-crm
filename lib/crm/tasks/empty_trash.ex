defmodule Crm.Tasks.EmptyTrash do
  @moduledoc """
  Empties the trash of a task: a task left there for its time is destroyed for good. A
  restore cancels the wait, and deleting it again starts it over (`process_manager :empty_trash`).
  """

  use Crm.Contracts.Tasks, process_manager: :empty_trash

  @impl true
  def purge(state), do: issue(%DestroyTask{task_id: state.task_id})
end

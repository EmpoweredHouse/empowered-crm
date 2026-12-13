defmodule Crm.Tasks.TaskSearchHits do
  @moduledoc "Search reads only the ID and title of each matching task."

  use Crm.Contracts.Tasks, read_model: :task_search_hits

  import Ecto.Query

  @spec page(String.t(), integer() | nil) :: [Row.t()]
  def page(term, page) do
    records =
      from r in "tasks",
        where: r.deleted == false,
        select: %{id: r.task_id, label: fragment("btrim(? ->> 'title')", r.data)}

    for {id, label} <- Crm.DirectorySearch.page(records, term, page),
        do: %Row{kind: :task, id: id, label: label}
  end
end

defmodule Crm.Tasks.SearchTasks do
  @moduledoc "A member's page of active tasks by title."

  use Crm.Contracts.Tasks, query: :search_tasks

  @impl true
  def search_tasks(%SearchTasks{term: term, page: page}, %{
        actor: %EhosContract.Actor{kind: :credential}
      }),
      do: Crm.Tasks.TaskSearchHits.page(term, page)
end

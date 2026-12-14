defmodule Crm.Industries.Directory do
  @moduledoc "The transactional directory, rebuilt from recorded changes."
  use Crm.Contracts.Industries, read_model: :industry_directory
  alias Crm.ReadModels

  @table %ReadModels{
    contract: Crm.Contracts.Industries,
    read_model: :industry_directory,
    table: "industry_directory",
    key: :tree_id
  }

  def current,
    do: ReadModels.get(@table, "directory") || %{tree_id: "directory", version: 0, industries: []}

  @impl true
  def industry_added(e), do: project(e)
  @impl true
  def industry_moved(e), do: project(e)
  @impl true
  def industry_renamed(e), do: project(e)
  @impl true
  def industry_archived(e), do: project(e)
  @impl true
  def industry_restored(e), do: project(e)
  @impl true
  def reset, do: ReadModels.reset(@table)

  defp project(e), do: ReadModels.put(@table, Crm.Industries.Tree.evolve(current(), e))
end

defmodule Crm.Industries.Query do
  @moduledoc "The directory as seen by authorized readers."
  use Crm.Contracts.Industries, query: :get_industry_tree
  @impl true
  def get_industry_tree(_, _), do: struct!(Row, Crm.Industries.Directory.current())
end

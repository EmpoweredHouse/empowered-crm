defmodule Crm.Campaigns.ListsTable do
  @moduledoc "The read model `lists`: each list with the people on it."

  use Crm.Contracts.Campaigns, read_model: :lists

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def created(%Created{} = e),
    do:
      ReadModels.put(Tables.lists(), %{
        list_id: e.list_id,
        name: e.name,
        member_ids: [],
        added_at: ReadModels.at(e)
      })

  @impl true
  def renamed(%Renamed{} = e), do: change(e, &%{&1 | name: e.name})

  @impl true
  def member_added(%MemberAdded{} = e),
    do: change(e, &%{&1 | member_ids: &1.member_ids ++ [e.person_id]})

  @impl true
  def member_removed(%MemberRemoved{} = e),
    do: change(e, &%{&1 | member_ids: &1.member_ids -- [e.person_id]})

  @impl true
  def reset, do: ReadModels.reset(Tables.lists())

  defp change(event, fun), do: ReadModels.update(Tables.lists(), event.list_id, fun)
end

defmodule Crm.Accounts.BlocklistTable do
  @moduledoc """
  The read model `blocklist`: the handles each member blocked, in lower case beside the row for
  the rule that a member blocks a handle once (`Crm.Supplier`). An unblocked handle leaves it.
  """

  use Crm.Contracts.Accounts, read_model: :blocklist

  alias Crm.ReadModels

  @doc "Where the rows are kept."
  def table,
    do: %ReadModels{
      contract: Crm.Contracts.Accounts,
      read_model: :blocklist,
      table: "blocklist",
      key: :blocklist_entry_id,
      columns: &%{owner_id: &1.owner_id, handle: String.downcase(&1.handle)}
    }

  @impl true
  def handle_blocked(%HandleBlocked{} = event) do
    ReadModels.put(
      table(),
      ReadModels.take(event, [:blocklist_entry_id, :owner_id, :handle])
      |> Map.put(:blocked_at, ReadModels.at(event))
    )
  end

  @impl true
  def handle_unblocked(%HandleUnblocked{blocklist_entry_id: id}),
    do: ReadModels.delete(table(), id)

  @impl true
  def reset, do: ReadModels.reset(table())
end

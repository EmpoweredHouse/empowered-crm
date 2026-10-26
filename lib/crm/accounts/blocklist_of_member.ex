defmodule Crm.Accounts.BlocklistOfMember do
  @moduledoc "The handles a member blocked, alphabetically."

  use Crm.Contracts.Accounts, query: :blocklist_of_member

  import Ecto.Query

  alias Crm.Accounts.BlocklistTable
  alias Crm.ReadModels

  @impl true
  def blocklist_of_member(%BlocklistOfMember{owner_id: owner}, _ctx) do
    ReadModels.rows(
      BlocklistTable.table(),
      from(r in "blocklist", where: r.owner_id == ^owner, order_by: r.handle),
      Row
    )
  end
end

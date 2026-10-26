defmodule Crm.Accounts.ConnectedAccountsOfMember do
  @moduledoc "A member's connected accounts, oldest first."

  use Crm.Contracts.Accounts, query: :connected_accounts_of_member

  import Ecto.Query

  alias Crm.Accounts.ConnectedAccountsTable
  alias Crm.ReadModels

  @impl true
  def connected_accounts_of_member(%ConnectedAccountsOfMember{owner_id: owner}, _ctx) do
    ReadModels.rows(
      ConnectedAccountsTable.table(),
      from(r in "connected_accounts",
        where: r.owner_id == ^owner,
        order_by: r.connected_account_id
      ),
      Row
    )
  end
end

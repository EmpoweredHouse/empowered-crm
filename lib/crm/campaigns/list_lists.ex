defmodule Crm.Campaigns.ListLists do
  @moduledoc "The lists, by name."

  use Crm.Contracts.Campaigns, query: :list_lists

  import Ecto.Query

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def list_lists(_query, _ctx),
    do:
      ReadModels.rows(
        Tables.lists(),
        from(r in "campaign_lists", order_by: [r.name, r.list_id]),
        Row
      )
end

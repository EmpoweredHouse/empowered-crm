defmodule Crm.Campaigns.ListCampaigns do
  @moduledoc "The campaigns, newest first, in any status or one."

  use Crm.Contracts.Campaigns, query: :list_campaigns

  import Ecto.Query

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def list_campaigns(%ListCampaigns{status: status}, _ctx) do
    query = from(r in "campaigns", order_by: [desc: r.added_at, asc: r.campaign_id])
    query = if status, do: where(query, [r], r.status == ^Atom.to_string(status)), else: query
    ReadModels.rows(Tables.campaigns(), query, Row)
  end
end

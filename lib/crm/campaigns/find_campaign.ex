defmodule Crm.Campaigns.FindCampaign do
  @moduledoc "One campaign, with its counters."

  use Crm.Contracts.Campaigns, query: :find_campaign

  import Ecto.Query

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def find_campaign(%FindCampaign{campaign_id: id}, _ctx),
    do:
      ReadModels.row(Tables.campaigns(), from(r in "campaigns", where: r.campaign_id == ^id), Row)
end

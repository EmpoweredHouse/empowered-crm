defmodule Crm.Campaigns.DeliveriesOfCampaign do
  @moduledoc "A campaign's deliveries, in the order they were queued."

  use Crm.Contracts.Campaigns, query: :deliveries_of_campaign

  import Ecto.Query

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def deliveries_of_campaign(%DeliveriesOfCampaign{campaign_id: id}, _ctx),
    do:
      ReadModels.rows(
        Tables.deliveries(),
        from(r in "campaign_deliveries",
          where: r.campaign_id == ^id,
          order_by: [r.queued_at, r.delivery_id]
        ),
        Row
      )
end

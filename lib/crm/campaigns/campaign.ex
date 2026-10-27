defmodule Crm.Campaigns.Campaign do
  @moduledoc """
  What a campaign decides: it is scheduled only with a subject, a text and a list, which the host
  reads from the draft (`Crm.Supplier`). Which status admits which command is the lifecycle's.
  """

  use Crm.Contracts.Campaigns, aggregate: :campaign

  @impl true
  def create_campaign(%CreateCampaign{} = c, _state),
    do:
      emit(%Written{
        campaign_id: c.campaign_id,
        name: c.name,
        subject: c.subject,
        body: c.body,
        list_id: c.list_id
      })

  @impl true
  def edit_campaign(%EditCampaign{} = c, _state),
    do:
      emit(%Edited{
        campaign_id: c.campaign_id,
        name: c.name,
        subject: c.subject,
        body: c.body,
        list_id: c.list_id
      })

  @impl true
  def schedule_campaign(%ScheduleCampaign{} = c, _state) do
    if Enum.all?([c.subject, c.text, c.list_id], &(&1 not in [nil, ""])),
      do: emit(%Scheduled{campaign_id: c.campaign_id, send_at: c.send_at}),
      else: reject(:ready)
  end

  @impl true
  def unschedule_campaign(%UnscheduleCampaign{campaign_id: id}, _state),
    do: emit(%Unscheduled{campaign_id: id})

  @impl true
  def cancel_campaign(%CancelCampaign{campaign_id: id}, _state),
    do: emit(%Cancelled{campaign_id: id})
end

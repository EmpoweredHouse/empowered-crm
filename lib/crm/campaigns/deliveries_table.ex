defmodule Crm.Campaigns.DeliveriesTable do
  @moduledoc "The read model `deliveries`: each person's message of a campaign, and what came of it."

  use Crm.Contracts.Campaigns, read_model: :deliveries

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @impl true
  def queued(%Queued{} = e) do
    ReadModels.put(Tables.deliveries(), %{
      delivery_id: e.delivery_id,
      campaign_id: e.campaign_id,
      person_id: e.person_id,
      state: :queued,
      reason: nil,
      failure: nil,
      message_id: nil,
      queued_at: ReadModels.at(e),
      sent_at: nil,
      opened_at: nil,
      clicked_at: nil
    })
  end

  @impl true
  def handed_over(%HandedOver{} = e), do: change(e, &%{&1 | state: :sending})

  @impl true
  def relayed(%Relayed{} = e),
    do: change(e, &%{&1 | state: :sent, message_id: e.message_id, sent_at: ReadModels.at(e)})

  @impl true
  def failed(%Failed{} = e),
    do: change(e, &%{&1 | state: :failed, failure: e.failure})

  @impl true
  def skipped(%Skipped{} = e),
    do: change(e, &%{&1 | state: :skipped, reason: e.reason})

  @impl true
  def message_opened(%MessageOpened{} = e),
    do: change(e, &%{&1 | opened_at: &1.opened_at || ReadModels.at(e)})

  @impl true
  def link_clicked(%LinkClicked{} = e),
    do: change(e, &%{&1 | clicked_at: &1.clicked_at || ReadModels.at(e)})

  @impl true
  def reset, do: ReadModels.reset(Tables.deliveries())

  defp change(event, fun), do: ReadModels.update(Tables.deliveries(), event.delivery_id, fun)
end

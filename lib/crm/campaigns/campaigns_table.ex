defmodule Crm.Campaigns.CampaignsTable do
  @moduledoc """
  The read model `campaigns`: each campaign, its status and its counters, kept from its
  deliveries' events: queued, sent, failed and skipped; opened and clicked once per delivery;
  unsubscribed from it.
  """

  use Crm.Contracts.Campaigns, read_model: :campaigns

  alias Crm.Campaigns.Tables
  alias Crm.ReadModels

  @counters %{queued: 0, sent: 0, failed: 0, skipped: 0, opened: 0, clicked: 0, unsubscribed: 0}

  @impl true
  def written(%Written{} = e) do
    at = ReadModels.at(e)

    ReadModels.put(
      Tables.campaigns(),
      ReadModels.take(e, [:campaign_id, :name, :subject, :body, :list_id])
      |> Map.merge(@counters)
      |> Map.merge(%{status: :draft, send_at: nil, added_at: at, changed_at: at})
    )
  end

  @impl true
  def edited(%Edited{} = e),
    do: change(e, &Map.merge(&1, ReadModels.take(e, [:name, :subject, :body, :list_id])))

  @impl true
  def scheduled(%Scheduled{} = e), do: change(e, &%{&1 | status: :scheduled, send_at: e.send_at})
  @impl true
  def unscheduled(%Unscheduled{} = e), do: change(e, &%{&1 | status: :draft, send_at: nil})
  @impl true
  def cancelled(%Cancelled{} = e), do: change(e, &%{&1 | status: :cancelled})
  @impl true
  def sending_started(%SendingStarted{} = e), do: change(e, &%{&1 | status: :sending})
  @impl true
  def sent(%Sent{} = e), do: change(e, &%{&1 | status: :sent})
  @impl true
  def sent_with_errors(%SentWithErrors{} = e),
    do: change(e, &%{&1 | status: :sent_with_errors})

  @impl true
  def queued(%Queued{} = e), do: count(e, :queued)
  @impl true
  def relayed(%Relayed{} = e), do: count(e, :sent)
  @impl true
  def failed(%Failed{} = e), do: count(e, :failed)
  @impl true
  def skipped(%Skipped{} = e), do: count(e, :skipped)

  # The links record an open and a click once per delivery, so each counts a delivery.
  @impl true
  def message_opened(%MessageOpened{} = e), do: count(e, :opened)
  @impl true
  def link_clicked(%LinkClicked{} = e), do: count(e, :clicked)

  @impl true
  def unsubscribed(%Unsubscribed{campaign_id: nil}), do: :ok
  def unsubscribed(%Unsubscribed{} = e), do: count(e, :unsubscribed)

  @impl true
  def reset, do: ReadModels.reset(Tables.campaigns())

  defp count(event, counter) do
    ReadModels.update(
      Tables.campaigns(),
      event.campaign_id,
      &Map.update!(&1, counter, fn n -> n + 1 end)
    )
  end

  defp change(event, fun) do
    ReadModels.update(Tables.campaigns(), event.campaign_id, fn row ->
      row |> fun.() |> Map.put(:changed_at, ReadModels.at(event))
    end)
  end
end

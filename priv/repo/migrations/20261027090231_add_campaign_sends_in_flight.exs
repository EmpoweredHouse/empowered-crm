defmodule Crm.Repo.Migrations.AddCampaignSendsInFlight do
  @moduledoc """
  The deliveries whose call to EHOS's mail API has begun and whose outcome the sender has not yet
  recorded (`Crm.Campaigns.Sender`): one still here when a run looks again may have been sent.
  """

  use Ecto.Migration

  def change do
    create table(:campaign_sends_in_flight, primary_key: false) do
      add :delivery_id, :text, primary_key: true
      add :started_at, :utc_datetime_usec, null: false
    end
  end
end

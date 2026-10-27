defmodule Crm.Repo.Migrations.AddCampaigns do
  @moduledoc "The read models of `crm.campaigns`: lists, campaigns, deliveries and suppressions."

  use Ecto.Migration

  def change do
    create table(:campaign_lists, primary_key: false) do
      add :list_id, :text, primary_key: true
      add :name, :text, null: false
      add :data, :map, null: false
    end

    create table(:campaigns, primary_key: false) do
      add :campaign_id, :text, primary_key: true
      add :status, :text, null: false
      add :send_at, :utc_datetime_usec
      add :added_at, :utc_datetime_usec, null: false
      add :data, :map, null: false
    end

    create index(:campaigns, [:status, :send_at])

    create table(:campaign_deliveries, primary_key: false) do
      add :delivery_id, :text, primary_key: true
      add :campaign_id, :text, null: false
      add :person_id, :text, null: false
      add :state, :text, null: false
      add :queued_at, :utc_datetime_usec, null: false
      add :sent_at, :utc_datetime_usec
      add :data, :map, null: false
    end

    create index(:campaign_deliveries, [:campaign_id, :state])
    create index(:campaign_deliveries, [:state, :queued_at])
    create index(:campaign_deliveries, [:sent_at])

    create table(:campaign_suppressions, primary_key: false) do
      add :person_id, :text, primary_key: true
      add :data, :map, null: false
    end
  end
end

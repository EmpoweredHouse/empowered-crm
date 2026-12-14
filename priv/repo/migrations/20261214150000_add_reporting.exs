defmodule Crm.Repo.Migrations.AddReporting do
  use Ecto.Migration

  def change do
    create table(:reporting_status, primary_key: false) do
      add :reporting_id, :text, primary_key: true
      add :data, :map, null: false
    end

    create table(:ecb_tables, primary_key: false) do
      add :observation_id, :text, primary_key: true
      add :digest, :text, null: false
      add :data, :map, null: false
    end

    create unique_index(:ecb_tables, [:digest])

    create table(:reporting_history, primary_key: false) do
      add :revision, :bigint, primary_key: true
      add :currency, :text, null: false
      add :policy, :integer, null: false
    end
  end
end

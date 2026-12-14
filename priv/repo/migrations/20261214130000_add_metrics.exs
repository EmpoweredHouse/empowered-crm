defmodule Crm.Repo.Migrations.AddMetrics do
  use Ecto.Migration

  def change do
    create table(:metrics, primary_key: false) do
      add :metric_id, :text, primary_key: true
      add :reserved_key, :text, null: false
      add :record_kind, :text, null: false
      add :data, :map, null: false
      add :active, :map
      add :enabled, :boolean, null: false
    end

    create index(:metrics, [:reserved_key])
    create index(:metrics, [:record_kind, :metric_id])

    create table(:metric_history, primary_key: false) do
      add :metric_id, :text, primary_key: true
      add :revision, :bigint, primary_key: true
      add :version, :bigint, null: false
      add :data, :map, null: false
    end

    create table(:metric_references, primary_key: false) do
      add :metric_id, :text, primary_key: true
    end
  end
end

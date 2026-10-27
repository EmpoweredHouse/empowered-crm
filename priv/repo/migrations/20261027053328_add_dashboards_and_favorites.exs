defmodule Crm.Repo.Migrations.AddDashboardsAndFavorites do
  @moduledoc """
  The dashboards' read model, and each member's favorites, which are the member's own and no
  business fact: a plain table, no contract (docs/data-model.md, "Decisions").
  """

  use Ecto.Migration

  def change do
    create table(:dashboards, primary_key: false) do
      add :dashboard_id, :text, primary_key: true
      add :title, :text
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:dashboards, [:deleted, :title])

    create table(:favorites, primary_key: false) do
      add :member_id, :text, primary_key: true
      add :kind, :text, primary_key: true
      add :record_id, :text, primary_key: true
      add :added_at, :utc_datetime_usec, null: false
    end
  end
end

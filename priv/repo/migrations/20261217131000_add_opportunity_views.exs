defmodule Crm.Repo.Migrations.AddOpportunityViews do
  use Ecto.Migration

  def change do
    create table(:opportunity_views, primary_key: false) do
      add :opportunity_view_id, :text, primary_key: true
      add :author_id, :text, null: false
      add :revision, :bigint, null: false
      add :shared, :boolean, null: false
      add :sealed, :map, null: false
    end

    create index(:opportunity_views, [:author_id, :opportunity_view_id])
  end
end

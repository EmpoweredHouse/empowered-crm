defmodule Crm.Repo.Migrations.AddWorkspaceViews do
  use Ecto.Migration

  def change do
    create table(:workspace_views, primary_key: false) do
      add :workspace_view_id, :text, primary_key: true
      add :author_id, :text, null: false
      add :kind, :text, null: false
      add :revision, :bigint, null: false
      add :sealed, :map, null: false
      add :changed_at, :utc_datetime_usec, null: false
    end

    create index(:workspace_views, [:author_id])
    create index(:workspace_views, [:kind, :workspace_view_id])
  end
end

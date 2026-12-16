defmodule Crm.Repo.Migrations.AddDirectoryViews do
  use Ecto.Migration

  def change do
    create table(:directory_views, primary_key: false) do
      add :member_id, :text, primary_key: true
      add :directory, :text, primary_key: true
      add :revision, :text, null: false
      add :sealed, :map, null: false
    end
  end
end

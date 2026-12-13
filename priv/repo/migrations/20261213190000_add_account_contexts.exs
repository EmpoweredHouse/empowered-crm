defmodule Crm.Repo.Migrations.AddAccountContexts do
  use Ecto.Migration

  def change do
    create table(:account_contexts, primary_key: false) do
      add :company_id, :text, primary_key: true
      add :active, :boolean, null: false, default: true
      add :brief, :map
      add :tags, :map
      add :rating, :integer
      add :brief_revision, :bigint, null: false, default: 0
      add :tags_revision, :bigint, null: false, default: 0
      add :rating_revision, :bigint, null: false, default: 0
    end
  end
end

defmodule Crm.Repo.Migrations.AddIndustryDirectory do
  use Ecto.Migration

  def change do
    create table(:industry_directory, primary_key: false) do
      add :tree_id, :text, primary_key: true
      add :data, :map, null: false
    end
  end
end

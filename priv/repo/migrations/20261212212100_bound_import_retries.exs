defmodule Crm.Repo.Migrations.BoundImportRetries do
  use Ecto.Migration

  def change do
    alter table(:import_retries) do
      add :attempts, :integer, null: false, default: 0
    end

    create index(:import_retries, [:connected_account_id, :kind, :checked_at, :digest],
             where: "attempts < 3"
           )
  end
end

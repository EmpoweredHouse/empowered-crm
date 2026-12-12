defmodule Crm.Repo.Migrations.AddImportRetries do
  use Ecto.Migration

  def change do
    create table(:import_retries, primary_key: false) do
      add :connected_account_id,
          references(:provider_tokens,
            column: :connected_account_id,
            type: :text,
            on_delete: :delete_all
          ),
          primary_key: true

      add :kind, :text, primary_key: true
      add :digest, :text, primary_key: true
      add :reference, :map, null: false
      add :checked_at, :utc_datetime_usec, null: false
    end

    create index(:import_retries, [:connected_account_id, :kind, :checked_at])
  end
end

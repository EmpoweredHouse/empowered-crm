defmodule Crm.Repo.Migrations.AddImportEligibility do
  use Ecto.Migration

  def change do
    alter table(:import_syncs) do
      add :attempt_id, :text
    end

    create table(:import_eligibility, primary_key: false) do
      add :observation_position, :bigint, primary_key: true
      add :owner_id, :text, null: false
      add :connected_account_id, :text, null: false
      add :revision_position, :bigint, null: false
      add :data, :map, null: false
    end

    create index(:import_eligibility, [:connected_account_id, :revision_position])
    create index(:import_eligibility, [:owner_id])
  end
end

defmodule Crm.Repo.Migrations.OrderEcbFetches do
  use Ecto.Migration

  def up do
    create table(:ecb_fetches, primary_key: false) do
      add :source, :text, primary_key: true
      add :request_id, :text
      add :validated_at, :utc_datetime_usec
    end

    drop_if_exists unique_index(:ecb_tables, [:digest])
  end

  # A reversal makes digest uniqueness impossible. Never delete evidence to roll back.
  def down do
    create unique_index(:ecb_tables, [:digest])
    drop table(:ecb_fetches)
  end
end

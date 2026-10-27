defmodule Crm.Repo.Migrations.AddProviderTokensAndImports do
  @moduledoc """
  What the imports keep outside the log: each connected account's provider tokens, encrypted
  with `PROVIDER_TOKEN_KEY` and deleted on disconnect, and where each import of an account has
  got to, with how its last run went, which is operational state and no business fact.
  """

  use Ecto.Migration

  def change do
    create table(:provider_tokens, primary_key: false) do
      add :connected_account_id, :text, primary_key: true
      add :provider, :text, null: false
      add :sealed, :binary, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end

    create table(:import_syncs, primary_key: false) do
      add :connected_account_id, :text, primary_key: true
      add :kind, :text, primary_key: true
      add :cursor, :text
      add :synced_at, :utc_datetime_usec
      add :failed_at, :utc_datetime_usec
      add :failure, :text
      add :failures, :integer, null: false, default: 0
    end
  end
end

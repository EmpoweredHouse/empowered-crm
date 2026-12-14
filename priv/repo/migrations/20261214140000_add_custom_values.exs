defmodule Crm.Repo.Migrations.AddCustomValues do
  use Ecto.Migration

  def change do
    for kind <- ~w(company person opportunity), model <- ~w(custom_values custom_value_changes) do
      create table("#{kind}_#{model}", primary_key: false) do
        add :record_id, :text, primary_key: true
        add :field_id, :text, primary_key: true
        add :revision, :bigint, primary_key: true
        add :lifecycle_revision, :bigint, null: false
        add :field_version, :bigint
        add :status, :text, null: false
        add :sealed, :map
      end
    end
  end
end

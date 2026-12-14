defmodule Crm.Repo.Migrations.AddCustomFields do
  use Ecto.Migration

  def change do
    create table(:custom_fields, primary_key: false) do
      add :field_id, :text, primary_key: true
      add :record_kind, :text, null: false
      add :status, :text, null: false
      add :reserved_name, :text, null: false
      add :reserved_key, :text, null: false
      add :data, :map, null: false
    end

    create index(:custom_fields, [:record_kind, :status, :field_id])
    create index(:custom_fields, [:record_kind, :reserved_name])
    create index(:custom_fields, [:record_kind, :reserved_key])

    create table(:custom_field_versions, primary_key: false) do
      add :field_id, :text, primary_key: true
      add :version, :bigint, primary_key: true
      add :data, :map, null: false
    end

    create table(:field_dependencies, primary_key: false) do
      add :field_id, :text, primary_key: true
    end
  end
end

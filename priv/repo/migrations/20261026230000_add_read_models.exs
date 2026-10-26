defmodule Crm.Repo.Migrations.AddReadModels do
  @moduledoc """
  The read models' tables. Each keeps a row's fields in `data`, in the log's form, and beside it
  the columns its queries filter and sort by (`Crm.ReadModels`).
  """

  use Ecto.Migration

  def change do
    create table(:companies, primary_key: false) do
      add :company_id, :text, primary_key: true
      add :name, :text
      add :domain, :text
      add :account_owner_id, :text
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:companies, [:deleted, :name])
    create index(:companies, [:domain], where: "NOT deleted")

    create table(:people, primary_key: false) do
      add :person_id, :text, primary_key: true
      add :sort_name, :text
      add :primary_email, :text
      add :company_id, :text
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:people, [:deleted, :sort_name])
    create index(:people, [:company_id])
    create index(:people, [:primary_email], where: "NOT deleted")

    create table(:opportunities, primary_key: false) do
      add :opportunity_id, :text, primary_key: true
      add :name, :text
      add :stage, :text, null: false
      add :company_id, :text
      add :point_of_contact_id, :text
      add :owner_id, :text
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:opportunities, [:deleted, :stage, :name])
    create index(:opportunities, [:company_id])
    create index(:opportunities, [:point_of_contact_id])

    create table(:notes, primary_key: false) do
      add :note_id, :text, primary_key: true
      add :record_ids, {:array, :text}, null: false
      add :added_at, :utc_datetime_usec, null: false
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:notes, [:record_ids], using: :gin)

    create table(:tasks, primary_key: false) do
      add :task_id, :text, primary_key: true
      add :record_ids, {:array, :text}, null: false
      add :assignee_id, :text
      add :status, :text, null: false
      add :due_at, :utc_datetime_usec
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:tasks, [:record_ids], using: :gin)
    create index(:tasks, [:assignee_id, :status])

    create table(:connected_accounts, primary_key: false) do
      add :connected_account_id, :text, primary_key: true
      add :owner_id, :text, null: false
      add :data, :map, null: false
    end

    create index(:connected_accounts, [:owner_id])

    create table(:blocklist, primary_key: false) do
      add :blocklist_entry_id, :text, primary_key: true
      add :owner_id, :text, null: false
      add :handle, :text, null: false
      add :data, :map, null: false
    end

    create index(:blocklist, [:owner_id, :handle])

    create table(:emails, primary_key: false) do
      add :message_id, :text, primary_key: true
      add :message_thread_id, :text, null: false
      add :connected_account_id, :text, null: false
      add :received_at, :utc_datetime_usec, null: false
      add :person_ids, {:array, :text}, null: false
      add :correspondent_ids, {:array, :text}, null: false
      add :data, :map, null: false
    end

    create index(:emails, [:message_thread_id])
    create index(:emails, [:person_ids], using: :gin)
    create index(:emails, [:correspondent_ids], using: :gin)

    create table(:thread_links, primary_key: false) do
      add :message_thread_id, :text, primary_key: true
      add :record_ids, {:array, :text}, null: false
      add :data, :map, null: false
    end

    create index(:thread_links, [:record_ids], using: :gin)

    create table(:meetings, primary_key: false) do
      add :calendar_event_id, :text, primary_key: true
      add :connected_account_id, :text, null: false
      add :starts_at, :utc_datetime_usec
      add :canceled, :boolean, null: false
      add :record_ids, {:array, :text}, null: false
      add :person_ids, {:array, :text}, null: false
      add :correspondent_ids, {:array, :text}, null: false
      add :data, :map, null: false
    end

    create index(:meetings, [:record_ids], using: :gin)
    create index(:meetings, [:person_ids], using: :gin)
    create index(:meetings, [:correspondent_ids], using: :gin)

    create table(:timeline_activities, primary_key: false) do
      add :activity_id, :text, primary_key: true
      add :record_id, :text, null: false
      add :happened_at, :utc_datetime_usec, null: false
      add :data, :map, null: false
    end

    create index(:timeline_activities, [:record_id, :happened_at])
  end
end

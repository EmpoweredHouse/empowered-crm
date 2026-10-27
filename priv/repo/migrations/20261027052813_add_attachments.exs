defmodule Crm.Repo.Migrations.AddAttachments do
  @moduledoc """
  The attachments' read model, and the files themselves, outside the log: a stored file's bytes,
  kept until its attachment, or the record it is attached to, is destroyed for good.
  """

  use Ecto.Migration

  def change do
    create table(:attachments, primary_key: false) do
      add :attachment_id, :text, primary_key: true
      add :record_id, :text, null: false
      add :file_id, :text, null: false
      add :added_at, :utc_datetime_usec, null: false
      add :deleted, :boolean, null: false
      add :data, :map, null: false
    end

    create index(:attachments, [:record_id, :deleted])
    create unique_index(:attachments, [:file_id])

    create table(:attachment_files, primary_key: false) do
      add :file_id, :text, primary_key: true
      add :bytes, :binary, null: false
      add :size, :bigint, null: false
      add :sha256, :text, null: false
      add :content_type, :text
      add :stored_at, :utc_datetime_usec, null: false
    end
  end
end

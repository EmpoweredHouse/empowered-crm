defmodule Crm.Repo.Migrations.ValidateAttachmentTargetKind do
  @moduledoc "Scans existing rows after the column addition has released its exclusive lock."
  use Ecto.Migration

  def up do
    execute "ALTER TABLE attachments VALIDATE CONSTRAINT attachments_target_kind"
  end
end

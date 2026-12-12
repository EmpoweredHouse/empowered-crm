defmodule Crm.Repo.Migrations.AddAttachmentTargetKind do
  @moduledoc "Keeps a new attachment's target field beside its public row. Old writers omit it."
  use Ecto.Migration

  def up do
    alter table(:attachments) do
      add :target_kind, :text
    end

    create constraint(:attachments, :attachments_target_kind,
             check:
               "target_kind IN ('company_id', 'person_id', 'opportunity_id', 'note_id', 'task_id', 'calendar_event_id')",
             validate: false
           )
  end
end

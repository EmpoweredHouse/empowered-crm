defmodule Crm.Repo.Migrations.AddWrittenAtToTimelineActivities do
  use Ecto.Migration

  # When a timeline row was written, which the database sets: the timeline is written after its
  # events commit, so a row's `happened_at` can be earlier than what a reader already read past.
  # The workflows' event trigger reads by this instead. Additive, so the release before it keeps
  # writing rows, which the default stamps.
  def change do
    alter table(:timeline_activities) do
      add :written_at, :utc_datetime_usec, null: false, default: fragment("clock_timestamp()")
    end

    create index(:timeline_activities, [:written_at])
  end
end

defmodule Crm.Repo.Migrations.AddWrittenAtToTimelineActivities do
  use Ecto.Migration

  # When a timeline row was written, which the database sets: the timeline is written after its
  # events commit, so a row's `happened_at` can be earlier than what a reader already read past.
  # The workflows' event trigger reads by this instead.
  #
  # The rows already there are left without it, and no reader takes them for new: the column is
  # added empty, which rewrites nothing, and its default set apart, for the rows written from
  # then on, by the release before this one too. Its index is the next migration's, made
  # concurrently.
  def up do
    alter table(:timeline_activities) do
      add :written_at, :utc_datetime_usec
    end

    execute "ALTER TABLE timeline_activities ALTER COLUMN written_at SET DEFAULT clock_timestamp()"
  end

  def down do
    alter table(:timeline_activities) do
      remove :written_at
    end
  end
end

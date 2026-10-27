defmodule Crm.Repo.Migrations.IndexTimelineActivitiesByWrittenAt do
  use Ecto.Migration

  # Made concurrently, so the release still running goes on writing the timeline meanwhile.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:timeline_activities, [:written_at], concurrently: true)
  end
end

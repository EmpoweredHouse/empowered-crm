defmodule Crm.Repo.Migrations.AddWorkflows do
  @moduledoc """
  The read models of `crm.workflows`, and what the runner keeps outside the log: each run's
  context (the trigger and what its steps found), and where the event trigger has read the
  timeline up to.
  """

  use Ecto.Migration

  def change do
    create table(:workflows, primary_key: false) do
      add :workflow_id, :text, primary_key: true
      add :name, :text, null: false
      add :data, :map, null: false
    end

    create table(:workflow_versions, primary_key: false) do
      add :version_id, :text, primary_key: true
      add :workflow_id, :text, null: false
      add :status, :text, null: false
      add :added_at, :utc_datetime_usec, null: false
      add :data, :map, null: false
    end

    create index(:workflow_versions, [:workflow_id])
    create index(:workflow_versions, [:status])

    create table(:workflow_runs, primary_key: false) do
      add :run_id, :text, primary_key: true
      add :workflow_id, :text, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :data, :map, null: false
    end

    create index(:workflow_runs, [:workflow_id, :started_at])

    create table(:workflow_run_contexts, primary_key: false) do
      add :run_id, :text, primary_key: true
      add :context, :map, null: false
    end

    create table(:workflow_cursors, primary_key: false) do
      add :name, :text, primary_key: true
      add :position, :utc_datetime_usec, null: false
    end
  end
end

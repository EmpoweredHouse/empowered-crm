defmodule Crm.Repo.Migrations.AddBookings do
  use Ecto.Migration

  def change do
    create table(:booking_register, primary_key: false) do
      add :booking_id, :text, primary_key: true
      add :revision, :bigint, primary_key: true
      add :position, :bigint, null: false
      add :company_id, :text, null: false
      add :opportunity_id, :text, null: false
      add :subject_id, :text
      add :sealed, :map
    end

    create unique_index(:booking_register, [:subject_id])
    create index(:booking_register, [:company_id])
    create index(:booking_register, [:opportunity_id])

    create table(:booking_day_benchmarks, primary_key: false) do
      add :benchmark_id, :text, primary_key: true
      add :revision, :bigint, primary_key: true
      add :annual_days, :integer, null: false
      add :source_code, :text, null: false
      add :from, :date, null: false
      add :through, :date, null: false
    end
  end
end

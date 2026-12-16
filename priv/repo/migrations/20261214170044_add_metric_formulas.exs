defmodule Crm.Repo.Migrations.AddMetricFormulas do
  use Ecto.Migration

  def change do
    for name <- [:metric_formula_history, :metric_formula_dependencies] do
      create table(name, primary_key: false) do
        add :metric_id, :text, primary_key: true
        add :revision, :bigint, primary_key: true
        add :data, :map, null: false
      end
    end
  end
end

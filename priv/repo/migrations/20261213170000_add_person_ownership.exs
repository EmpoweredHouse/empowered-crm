defmodule Crm.Repo.Migrations.AddPersonOwnership do
  use Ecto.Migration

  def change do
    create table(:person_ownership, primary_key: false) do
      add :person_id, :text, primary_key: true
      add :owner_id, :text
    end
  end
end

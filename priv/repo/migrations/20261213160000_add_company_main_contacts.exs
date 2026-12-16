defmodule Crm.Repo.Migrations.AddCompanyMainContacts do
  use Ecto.Migration

  def change do
    create table(:company_main_contacts, primary_key: false) do
      add :company_id, :text, primary_key: true
      add :person_id, :text
      add :active, :boolean, null: false
      add :revision, :text, null: false
    end

    create index(:company_main_contacts, [:person_id], where: "person_id IS NOT NULL")

    create table(:main_contact_employment, primary_key: false) do
      add :person_id, :text, primary_key: true
      add :company_id, :text
      add :active, :boolean, null: false
      add :revision, :text, null: false
    end

    create index(:main_contact_employment, [:company_id])
  end
end

defmodule Crm.Repo.Migrations.AddCompanyQualifications do
  use Ecto.Migration

  def change do
    create table(:company_qualifications, primary_key: false) do
      add :company_id, :text, primary_key: true
      add :icp, :boolean
      add :employee_count, :bigint
      add :industry_id, :text

      for revision <- [
            :icp_revision,
            :employee_count_revision,
            :industry_revision,
            :lifecycle_revision
          ] do
        add revision, :bigint, null: false, default: 0
      end
    end
  end
end

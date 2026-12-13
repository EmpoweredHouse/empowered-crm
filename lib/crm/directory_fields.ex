defmodule Crm.DirectoryFields do
  @moduledoc "Fields available to a directory with or without company relationships."
  @spec options(atom(), boolean()) :: map()
  def options(:company, _) do
    %{
      grouping: "owner",
      columns: ~w(name domain revenue owner added),
      sorts: ~w(name domain owner added),
      fields: ~w(name domain_name annual_revenue account_owner_id company_id),
      picker: false
    }
  end

  def options(:person, true),
    do: %{
      grouping: "company",
      columns: ~w(name email company job added),
      sorts: ~w(surname name email company job added),
      fields: ~w(job_title company_id),
      picker: true
    }

  def options(:person, false),
    do: %{
      grouping: nil,
      columns: ~w(name email job added),
      sorts: ~w(surname name email job added),
      fields: ~w(job_title),
      picker: false
    }
end

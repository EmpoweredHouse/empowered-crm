defmodule Crm.Companies.CompanyDirectoryRows do
  @moduledoc "The directory fields of current company rows, with no separate projection."

  use Crm.Contracts.Companies, read_model: :company_directory_rows

  import Ecto.Query
  alias Crm.Companies.CompaniesTable
  alias Crm.{DirectoryPage, ReadModels}

  @catalogue %{
    company: %{
      "company_id" => :identifier,
      "name" => :text,
      "domain_name" => :text,
      "account_owner_id" => :identifier,
      "annual_revenue" => :money
    }
  }

  @spec page(map()) :: [Row.t()]
  def page(params) do
    case DirectoryPage.prepare(params, :company, @catalogue) do
      {:ok, page} -> read(params, page)
      _ -> []
    end
  end

  defp read(params, page) do
    table = %{CompaniesTable.table() | read_model: :company_directory_rows}

    fields = %{
      "company_id" => dynamic([c], c.company_id),
      "name" => dynamic([c], c.name),
      "domain_name" => dynamic([c], fragment("? #>> '{domain_name,primary_link_url}'", c.data)),
      "account_owner_id" => dynamic([c], c.account_owner_id),
      "annual_revenue" => {
        dynamic([c], fragment("(? #>> '{annual_revenue,amount_micros}')::bigint", c.data)),
        dynamic([c], fragment("? #>> '{annual_revenue,currency_code}'", c.data))
      }
    }

    filter = DirectoryPage.predicate(page.tree, fields)
    search = DirectoryPage.search([fields["name"]], params.q)
    order = [{page.direction, sort(params.sort || :name, fields)}]

    query =
      from c in table.table,
        where: c.deleted == ^(params.in_trash == true),
        where: ^filter,
        where: ^search,
        order_by: ^order,
        order_by: [asc: c.company_id],
        limit: ^page.limit,
        offset: ^page.offset

    ReadModels.rows(table, query, Row, log: false)
  end

  defp sort(:name, fields), do: DirectoryPage.normalized(fields["name"])
  defp sort(:domain, fields), do: DirectoryPage.normalized(fields["domain_name"])
  defp sort(:owner, fields), do: DirectoryPage.normalized(fields["account_owner_id"])
  defp sort(:added, _), do: dynamic([c], fragment("(? ->> 'added_at')::timestamptz", c.data))
end

defmodule Crm.Companies.PageCompanies do
  @moduledoc "A member's current page of companies."

  use Crm.Contracts.Companies, query: :page_companies

  @impl true
  def page_companies(%PageCompanies{} = params, %{actor: %EhosContract.Actor{kind: :credential}}),
    do: Crm.Companies.CompanyDirectoryRows.page(params)
end

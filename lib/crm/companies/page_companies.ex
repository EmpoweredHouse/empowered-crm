defmodule Crm.Companies.CompanyDirectoryRows do
  @moduledoc "The directory fields of current company rows, with no separate projection."

  use Crm.Contracts.Companies, read_model: :company_directory_rows

  import Ecto.Query
  alias Crm.Companies.{CompaniesTable, Qualifications}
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

  @spec page(map(), struct()) :: [Row.t()]
  def page(params, actor) do
    ReadModels.consistent(fn ->
      with {:ok, page, selection} <- selection(params, actor) do
        query =
          from c in selection,
            order_by: ^page.order,
            order_by: [asc: c.company_id],
            limit: ^page.limit,
            offset: ^page.offset

        table = %{CompaniesTable.table() | read_model: :company_directory_rows}
        ReadModels.rows(table, query, Row, log: false)
      else
        _ -> []
      end
    end)
  end

  @doc "Unpaged, authorized company selection. Consume inside the caller's consistent snapshot."
  @spec selection(map(), struct()) :: {:ok, map(), Ecto.Query.t()} | :invalid
  def selection(params, actor) do
    with true <-
           Crm.Authorizer.permits?(
             actor,
             Crm.Contracts.Companies,
             "company_id",
             ~w(crm.page_companies crm.list_companies crm.find_company)
           ),
         catalogue = catalogue(actor),
         group = Map.get(params, :group_by),
         true <- group in [nil, :owner] or Map.has_key?(catalogue.company, to_string(group)),
         {:ok, page} <- DirectoryPage.prepare(params, :company, catalogue),
         qualified =
           group in [:icp, :industry_id] or
             Enum.any?(~w(icp employee_count industry_id), &DirectoryPage.uses?(page.tree, &1)),
         true <- not qualified or Qualifications.complete?() do
      {query, order} = select_companies(params, page, qualified)
      {:ok, Map.merge(page, %{order: order, industry_nodes: catalogue[:industry_nodes]}), query}
    else
      _ -> :invalid
    end
  end

  @spec catalogue(struct()) :: map()
  def catalogue(actor) do
    if Qualifications.allowed?(actor, "crm.list_company_qualifications") do
      fields = Map.merge(@catalogue.company, %{"icp" => :boolean, "employee_count" => :count})

      with true <- Crm.Authorizer.direct?(actor, "crm.get_industry_tree"),
           true <- Qualifications.tree_ready?(),
           {:ok, tree} <- EhosContract.call({:query, "crm.get_industry_tree"}, %{}, actor: actor) do
        active = for n <- tree.industries, not n.archived, do: n.industry_id

        %{
          company: Map.put(fields, "industry_id", {:choice, active}),
          industry_nodes: tree.industries
        }
      else
        _ -> %{company: fields}
      end
    else
      @catalogue
    end
  end

  defp select_companies(params, page, qualified) do
    fields = %{
      "icp" => dynamic([_, q], q.icp),
      "industry_id" => dynamic([_, q], q.industry_id),
      "employee_count" => dynamic([_, q], q.employee_count),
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

    companies = CompaniesTable.table().table

    source =
      if qualified,
        do:
          from(c in companies,
            join: q in "company_qualifications",
            on: c.company_id == q.company_id
          ),
        else: companies

    query =
      from c in source,
        where: c.deleted == ^(params.in_trash == true),
        where: ^filter,
        where: ^search

    {query, order}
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
  def page_companies(%PageCompanies{} = params, %{
        actor: %EhosContract.Actor{kind: :credential} = actor
      }),
      do: Crm.Companies.CompanyDirectoryRows.page(params, actor)
end

defmodule Crm.People.PagePeople do
  @moduledoc "A member's current page of people."

  use Crm.Contracts.People, query: :page_people
  import Ecto.Query
  alias Crm.{Authorizer, DirectoryPage, ReadModels}
  alias Crm.People.PeopleTable

  @catalogue %{person: %{"company_id" => :identifier, "job_title" => :text}}

  @impl true
  def page_people(%PagePeople{} = params, %{actor: %EhosContract.Actor{kind: :credential} = actor}) do
    with {:ok, page} <- DirectoryPage.prepare(params, :person, @catalogue),
         true <- permitted?(actor, params.sort, page.tree) do
      read(params, page)
    else
      _ -> []
    end
  end

  defp permitted?(actor, sort, tree) do
    (sort != :company and not DirectoryPage.uses?(tree, "company_id")) or
      Authorizer.companies?(actor)
  end

  defp read(params, page) do
    fields = %{"company_id" => dynamic([p], p.company_id), "job_title" => job()}
    filter = DirectoryPage.predicate(page.tree, fields)
    search = DirectoryPage.search([name(), email(), job()], params.q)
    order = Enum.map(sort(params.sort || :surname), &{page.direction, &1})

    query =
      from p in source(params.sort),
        where: p.deleted == ^(params.in_trash == true),
        where: ^filter,
        where: ^search,
        order_by: ^order,
        order_by: [asc: p.person_id],
        limit: ^page.limit,
        offset: ^page.offset

    ReadModels.rows(PeopleTable.table(), query, Row, log: false)
  end

  defp source(:company) do
    from p in "people",
      left_join: c in "companies",
      on: c.company_id == p.company_id and not c.deleted
  end

  defp source(_), do: "people"

  defp name do
    dynamic(
      [p],
      fragment(
        "btrim(concat_ws(' ', btrim(? #>> '{name,first_name}'), btrim(? #>> '{name,last_name}')))",
        p.data,
        p.data
      )
    )
  end

  defp email, do: dynamic([p], fragment("? #>> '{emails,primary_email}'", p.data))
  defp job, do: dynamic([p], fragment("? ->> 'job_title'", p.data))

  defp sort(:surname) do
    [
      DirectoryPage.normalized(dynamic([p], fragment("? #>> '{name,last_name}'", p.data))),
      DirectoryPage.normalized(dynamic([p], fragment("? #>> '{name,first_name}'", p.data)))
    ]
  end

  defp sort(:name), do: [DirectoryPage.normalized(name())]
  defp sort(:email), do: [DirectoryPage.normalized(email())]
  defp sort(:job), do: [DirectoryPage.normalized(job())]
  defp sort(:company), do: [DirectoryPage.normalized(dynamic([_, c], c.name))]
  defp sort(:added), do: [dynamic([p], fragment("(? ->> 'added_at')::timestamptz", p.data))]
end

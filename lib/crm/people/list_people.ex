defmodule Crm.People.ListPeople do
  @moduledoc "The people, by name: all of them or a company's, active or in the trash."

  use Crm.Contracts.People, query: :list_people

  import Ecto.Query

  alias Crm.People.PeopleTable
  alias Crm.ReadModels

  @impl true
  def list_people(%ListPeople{company_id: company, in_trash: in_trash}, _ctx) do
    deleted = in_trash == true

    query =
      from(r in "people", where: r.deleted == ^deleted, order_by: [r.sort_name, r.person_id])

    query = if company, do: where(query, [r], r.company_id == ^company), else: query
    ReadModels.rows(PeopleTable.table(), query, Row)
  end
end

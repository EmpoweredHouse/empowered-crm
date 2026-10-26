defmodule Crm.People.FindPerson do
  @moduledoc "One person, in the trash or not."

  use Crm.Contracts.People, query: :find_person

  import Ecto.Query

  alias Crm.People.PeopleTable
  alias Crm.ReadModels

  @impl true
  def find_person(%FindPerson{person_id: id}, _ctx),
    do: ReadModels.row(PeopleTable.table(), from(r in "people", where: r.person_id == ^id), Row)
end

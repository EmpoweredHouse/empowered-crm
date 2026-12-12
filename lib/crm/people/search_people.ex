defmodule Crm.People.PersonSearchHits do
  @moduledoc "Person search hits use the current name, which erasure clears in the people table."

  use Crm.Contracts.People, read_model: :person_search_hits

  import Ecto.Query

  @spec page(String.t(), integer() | nil) :: [Row.t()]
  def page(term, page) do
    records =
      from p in "people",
        where: p.deleted == false and not is_nil(p.sort_name),
        select: %{
          id: p.person_id,
          label:
            fragment(
              "btrim(concat_ws(' ', btrim(? #>> '{name,first_name}'), btrim(? #>> '{name,last_name}')))",
              p.data,
              p.data
            )
        }

    for {id, label} <- Crm.DirectorySearch.page(records, term, page),
        do: %Row{kind: :person, id: id, label: label}
  end
end

defmodule Crm.People.SearchPeople do
  @moduledoc "A member's page of active people by display name."

  use Crm.Contracts.People, query: :search_people

  @impl true
  def search_people(%SearchPeople{term: term, page: page}, %{
        actor: %EhosContract.Actor{kind: :credential}
      }),
      do: Crm.People.PersonSearchHits.page(term, page)
end

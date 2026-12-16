defmodule Crm.Opportunities.PersonOpportunityRows do
  @moduledoc "One page of explicit point-of-contact relationships in a consistent directory snapshot."
  use Crm.Contracts.Opportunities, read_model: :person_opportunity_rows

  import Ecto.Query
  alias Crm.{Communication, Repo}

  @spec page(String.t(), integer() | nil) :: [Row.t()]
  def page(id, nil), do: page(id, 1)

  def page(id, page) when page in 1..1000 do
    Communication.snapshot(fn ->
      erased = EhosContract.Personal.erased_among(Crm.Accounts.DirectoryReads, [{:person, id}])
      if MapSet.size(erased) == 0, do: active(id, page), else: []
    end)
  end

  def page(_, _), do: []

  defp active(id, page) do
    query =
      from o in "opportunities",
        join: p in "people",
        on: p.person_id == o.point_of_contact_id,
        where: o.point_of_contact_id == ^id and not o.deleted and not p.deleted,
        order_by: [asc_nulls_last: o.name, asc: o.opportunity_id],
        limit: 25,
        offset: ^((page - 1) * 25),
        select: {o.opportunity_id, o.name, o.stage}

    for {key, name, stage} <- Repo.all(query, log: false),
        do: %Row{opportunity_id: key, name: name, stage: String.to_existing_atom(stage)}
  end
end

defmodule Crm.Opportunities.OpportunitiesOfPerson do
  @moduledoc "The active opportunities naming the selected person."
  use Crm.Contracts.Opportunities, query: :opportunities_of_person

  @impl true
  def opportunities_of_person(%OpportunitiesOfPerson{person_id: id, page: page}, %{
        actor: %EhosContract.Actor{kind: :credential}
      }),
      do: Crm.Opportunities.PersonOpportunityRows.page(id, page)
end

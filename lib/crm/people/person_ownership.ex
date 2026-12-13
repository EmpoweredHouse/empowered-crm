defmodule Crm.People.PersonOwnership do
  @moduledoc "One row per surviving person, including unassigned people and people in trash."
  use Crm.Contracts.People, read_model: :person_ownership

  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]

  @table "person_ownership"
  @subscription "crm.people:read_model:person_ownership"

  @spec find(String.t()) :: Row.t() | nil
  def find(id) do
    partial =
      from s in EhosContract.SubscriptionRecord,
        where: s.name == @subscription and s.status in ^EhosContract.SubscriptionRecord.behind(),
        select: 1

    repo().one(
      from p in person(id),
        where: not exists(subquery(partial)),
        select: %Row{person_id: p.person_id, owner_id: p.owner_id}
    )
  end

  @impl true
  def added(event) do
    {1, _} = repo().insert_all(@table, [%{person_id: event.person_id}])
    :ok
  end

  @impl true
  def ownership_claimed(event), do: assign(event.person_id, event.owner_id)

  @impl true
  def ownership_released(event), do: assign(event.person_id, nil)

  defp assign(id, owner) do
    {1, _} = repo().update_all(person(id), set: [owner_id: owner])
    :ok
  end

  @impl true
  def details_changed(_event), do: :ok
  @impl true
  def company_changed(_event), do: :ok
  @impl true
  def deleted(_event), do: :ok
  @impl true
  def restored(_event), do: :ok

  @impl true
  def destroyed(event) do
    repo().delete_all(person(event.person_id))
    :ok
  end

  # No personal fields are copied. Destruction removes the IDs in the append transaction.
  @impl true
  def forget(:person, _id), do: :ok

  @impl true
  def reset do
    repo().delete_all(@table)
    :ok
  end

  defp person(id), do: from(p in @table, where: p.person_id == ^id)
end

defmodule Crm.People.FindPersonOwnership do
  @moduledoc "The requested person's current ownership, when replay is complete."
  use Crm.Contracts.People, query: :find_person_ownership

  @impl true
  def find_person_ownership(%FindPersonOwnership{person_id: id}, _ctx),
    do: Crm.People.PersonOwnership.find(id)
end

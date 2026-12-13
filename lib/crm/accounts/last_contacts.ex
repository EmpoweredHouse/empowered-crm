defmodule Crm.Accounts.DirectoryReads do
  @moduledoc "Repo adapter for erasure checks whose SQL parameters contain directory request IDs."
  @spec all(Ecto.Query.t()) :: list()
  def all(query), do: Crm.Repo.all(query, log: false)
end

defmodule Crm.Accounts.LastContactRows do
  @moduledoc "One authorized directory batch in request order, with a single viewer coverage state."
  use Crm.Contracts.Accounts, read_model: :last_contact_rows
  import Ecto.Query
  alias Crm.{Authorizer, Communication, Repo}
  alias EhosContract.Personal

  @spec read(atom(), [String.t()], EhosContract.Actor.t()) :: [Row.t()]
  def read(kind, ids, actor) do
    Communication.snapshot(fn ->
      with true <- valid?(ids),
           true <- allowed?(kind, actor),
           true <- active?(kind, ids),
           people <- people(kind, ids, actor),
           {dates, freshness} <- Crm.Import.ContactBatch.read(people, actor, DateTime.utc_now()) do
        for id <- ids, do: %Row{record_id: id, last_contact_at: dates[id], freshness: freshness}
      else
        _ -> []
      end
    end)
  end

  defp valid?(ids) do
    length(ids) in 1..100 and Enum.uniq(ids) == ids and
      Enum.all?(ids, &(String.trim(&1) == &1 and &1 != "" and not String.contains?(&1, <<0>>)))
  end

  defp allowed?(:person, actor), do: Authorizer.people?(actor)
  defp allowed?(:company, actor), do: Authorizer.companies?(actor)

  defp active?(kind, ids) do
    {table, key} =
      if kind == :person, do: {"people", :person_id}, else: {"companies", :company_id}

    query =
      from r in table, where: not r.deleted and field(r, ^key) in ^ids, select: field(r, ^key)

    found = Repo.all(query, log: false)

    length(found) == length(ids) and
      MapSet.size(
        Personal.erased_among(Crm.Accounts.DirectoryReads, Enum.map(found, &{kind, &1}))
      ) == 0
  end

  defp people(:person, ids, _actor), do: Map.new(ids, &{&1, &1})

  defp people(:company, ids, actor) do
    if Authorizer.people?(actor) do
      query =
        from p in "people",
          where: not p.deleted and p.company_id in ^ids,
          select: {p.person_id, p.company_id}

      rows = Repo.all(query, log: false)

      erased =
        Personal.erased_among(
          Crm.Accounts.DirectoryReads,
          Enum.map(rows, fn {id, _} -> {:person, id} end)
        )

      for {id, company} <- rows, {"person", id} not in erased, into: %{}, do: {id, company}
    else
      %{}
    end
  end
end

defmodule Crm.Accounts.LastContacts do
  @moduledoc "The member-only last contact query."
  use Crm.Contracts.Accounts, query: :last_contacts

  @impl true
  def last_contacts(%LastContacts{kind: kind, record_ids: ids}, %{
        actor: %EhosContract.Actor{kind: :credential} = actor
      }),
      do: Crm.Accounts.LastContactRows.read(kind, ids, actor)
end

defmodule Crm.Tasks.PageAccess do
  @moduledoc "The access decision for each task in a single database selection."

  import Ecto.Query
  alias Crm.Authorizer

  @doc """
  Returns a SQL expression on the task binding for the current viewer.
  Only readable, hidden and restricted are conclusive. Any other value,
  including NULL, withholds the entire page.
  """
  @spec decision(EhosContract.Actor.t()) :: Ecto.Query.DynamicExpr.t()
  def decision(actor) do
    companies =
      allowed?(
        actor,
        Crm.Contracts.Companies,
        "company_id",
        ~w(crm.list_companies crm.find_company)
      )

    people =
      allowed?(actor, Crm.Contracts.People, "person_id", ~w(crm.list_people crm.find_person))

    deals =
      allowed?(
        actor,
        Crm.Contracts.Opportunities,
        "opportunity_id",
        ~w(crm.list_opportunities crm.find_opportunity)
      )

    # Unrestricted list and find cover every ID of that type, including links
    # accepted after destruction. Check the same ordered IDs as Crm.Links.ids/1.
    dynamic(
      [t],
      fragment(
        """
        CASE WHEN
          (?->'company_ids') || (?->'person_ids') || (?->'opportunity_ids') = to_jsonb(?)
          AND (?->'company_ids' = '[]'::jsonb OR ?)
          AND (?->'person_ids' = '[]'::jsonb OR ?)
          AND (?->'opportunity_ids' = '[]'::jsonb OR ?)
        THEN 'readable' ELSE 'unavailable' END
        """,
        t.data,
        t.data,
        t.data,
        t.record_ids,
        t.data,
        ^companies,
        t.data,
        ^people,
        t.data,
        ^deals
      )
    )
  end

  defp allowed?(actor, contract, dimension, grants),
    do:
      Enum.all?(grants, &Authorizer.direct?(actor, &1)) and
        Authorizer.permits?(actor, contract, dimension, grants)
end

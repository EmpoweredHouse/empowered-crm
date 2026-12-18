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

    dynamic(
      [t],
      fragment(
        """
        CASE WHEN
          jsonb_array_length(?->'company_ids') + jsonb_array_length(?->'person_ids')
            + jsonb_array_length(?->'opportunity_ids') = cardinality(?)
          AND NOT EXISTS (SELECT FROM jsonb_array_elements_text(?->'company_ids') link(id)
            WHERE NOT ? OR NOT EXISTS (SELECT FROM companies c WHERE c.company_id = link.id))
          AND NOT EXISTS (SELECT FROM jsonb_array_elements_text(?->'person_ids') link(id)
            WHERE NOT ? OR NOT EXISTS (SELECT FROM people p WHERE p.person_id = link.id))
          AND NOT EXISTS (SELECT FROM jsonb_array_elements_text(?->'opportunity_ids') link(id)
            WHERE NOT ? OR NOT EXISTS (SELECT FROM opportunities o WHERE o.opportunity_id = link.id))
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

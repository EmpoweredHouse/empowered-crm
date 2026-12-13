defmodule Crm.Companies.MainContacts do
  @moduledoc """
  Selection and employment folded together in log order. Event IDs distinguish
  returning to a previous employer or selection from staying there.
  """
  use Crm.Contracts.Companies, read_model: :company_main_contacts

  import Ecto.Query
  import Crm.ReadModels, only: [repo: 0]

  @subscription "crm.companies:read_model:company_main_contacts"
  @companies "company_main_contacts"
  @people "main_contact_employment"

  @spec find(String.t(), String.t() | nil) :: Row.t() | nil
  def find(company, candidate) do
    {row, _eligible} = snapshot(company, candidate)
    row
  end

  @spec facts(map()) :: map()
  def facts(given) do
    {row, eligible} = snapshot(given.company_id, given[:person_id])
    current = row != nil and row.revision == given.expected_revision

    if Map.has_key?(given, :person_id) do
      %{revision_current: current, eligible_employee: eligible}
    else
      %{revision_current: current, contact_present: row != nil and row.person_id != nil}
    end
  end

  # One statement gives the query the same consistent view as the locked supplier.
  defp snapshot(company, candidate) do
    partial =
      from s in EhosContract.SubscriptionRecord,
        where: s.name == @subscription and s.status in ^EhosContract.SubscriptionRecord.behind(),
        select: 1

    query =
      from c in @companies,
        left_join: p in @people,
        on: p.person_id == type(^candidate, :string),
        where: c.company_id == ^company and c.active and not exists(subquery(partial)),
        select: {c.person_id, c.revision, p.revision, p.active, p.company_id}

    case repo().one(query) do
      nil ->
        {nil, false}

      {person, selection, employment, active, employer} ->
        revision =
          [company, person, selection, candidate, employment]
          |> :erlang.term_to_binary()
          |> then(&:crypto.hash(:sha256, &1))
          |> Base.url_encode64(padding: false)

        {%Row{company_id: company, person_id: person, revision: revision},
         active == true and employer == company}
    end
  end

  @impl true
  def added(event) do
    {1, _} =
      repo().insert_all(@companies, [
        %{company_id: event.company_id, active: true, revision: event.__meta__.id}
      ])

    :ok
  end

  @impl true
  def main_contact_selected(event), do: select_contact(event, event.person_id)

  @impl true
  def main_contact_cleared(event), do: select_contact(event, nil)

  defp select_contact(event, person) do
    {1, _} =
      repo().update_all(company(event), set: [person_id: person, revision: event.__meta__.id])

    :ok
  end

  @impl true
  def deleted(event), do: lifecycle(event, false)

  @impl true
  def restored(event), do: lifecycle(event, true)

  defp lifecycle(event, active) do
    {1, _} =
      repo().update_all(company(event),
        set: [active: active, person_id: nil, revision: event.__meta__.id]
      )

    :ok
  end

  @impl true
  def destroyed(event) do
    repo().delete_all(company(event))

    repo().update_all(from(p in @people, where: p.company_id == ^event.company_id),
      set: [company_id: nil, revision: event.__meta__.id]
    )

    :ok
  end

  @impl true
  def person_added(event) do
    {1, _} =
      repo().insert_all(@people, [
        %{
          person_id: event.person_id,
          company_id: event.company_id,
          active: true,
          revision: event.__meta__.id
        }
      ])

    :ok
  end

  @impl true
  def person_company_changed(event) do
    change_person(event, company_id: event.company_id)
    invalidate(event, event.company_id)
  end

  @impl true
  def person_deleted(event) do
    change_person(event, active: false)
    invalidate(event, nil)
  end

  @impl true
  def person_restored(event), do: change_person(event, active: true)

  @impl true
  def person_destroyed(event) do
    repo().delete_all(person(event))
    invalidate(event, nil)
  end

  defp change_person(event, changes) do
    {1, _} = repo().update_all(person(event), set: [revision: event.__meta__.id] ++ changes)
    :ok
  end

  defp invalidate(event, employer) do
    query =
      from c in @companies,
        where: c.person_id == ^event.person_id,
        update: [
          set: [
            revision: ^event.__meta__.id,
            person_id:
              fragment(
                "CASE WHEN ? = ? THEN ? END",
                c.company_id,
                type(^employer, :string),
                c.person_id
              )
          ]
        ]

    repo().update_all(query, [])
    :ok
  end

  defp company(event), do: from(c in @companies, where: c.company_id == ^event.company_id)
  defp person(event), do: from(p in @people, where: p.person_id == ^event.person_id)

  @impl true
  # Only stable IDs and lifecycle flags survive. No personal fields are copied.
  def forget(:person, _id), do: :ok

  @impl true
  def reset do
    repo().delete_all(@companies)
    repo().delete_all(@people)
    :ok
  end
end

defmodule Crm.Companies.FindCompanyMainContact do
  @moduledoc "The active company's selection and revision for a prospective change."
  use Crm.Contracts.Companies, query: :find_company_main_contact

  @impl true
  def find_company_main_contact(%FindCompanyMainContact{} = params, _ctx),
    do: Crm.Companies.MainContacts.find(params.company_id, params.candidate_id)
end

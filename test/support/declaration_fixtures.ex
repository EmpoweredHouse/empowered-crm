defmodule Crm.DeclarationFixtures do
  @moduledoc "Credentialed examples for the mixed declaration gate."
  import CrmWeb.ApiCase

  @spec requests(String.t(), String.t()) :: map()
  def requests("select_main_contact", token) do
    {company, person} = employee(token)
    {_, outsider} = employee(token)
    stale = selection(token, company, person)
    accepted(command(token, "crm.select_main_contact", stale))

    %{
      success: selection(token, company, person),
      rejection: %{},
      refusals: %{
        "main_contact_is_active_employee" => selection(token, company, outsider),
        "main_contact_revision_is_current" => stale
      }
    }
  end

  def requests("clear_main_contact", token) do
    {company, person} = employee(token)
    {empty, _} = employee(token)
    accepted(command(token, "crm.select_main_contact", selection(token, company, person)))

    %{
      success: clear(token, company),
      rejection: %{},
      refusals: %{"main_contact_is_present" => clear(token, empty)}
    }
  end

  def requests("find_company_main_contact", token) do
    {company, person} = employee(token)
    {other, outsider} = employee(token)
    accepted(command(token, "crm.select_main_contact", selection(token, other, outsider)))
    accepted(command(token, "crm.select_main_contact", selection(token, company, person)))

    %{
      success: %{company_id: company},
      read_grants: ~w(crm.list_companies crm.find_company crm.list_people crm.find_person),
      expected: %{"company_id" => company, "person_id" => person}
    }
  end

  def requests("claim_person_ownership", token) do
    %{
      success: person(token),
      rejection: %{},
      refusals: %{"only_an_unowned_person" => claimed(token, "other-owner")}
    }
  end

  def requests("release_person_ownership", token) do
    params = person(token)
    accepted(command(token, "crm.claim_person_ownership", params))

    %{
      success: params,
      rejection: %{},
      refusals: %{"only_the_person_owner" => claimed(token, "other-owner")}
    }
  end

  def requests("find_person_ownership", token) do
    claimed(token, "other-owner")
    params = claimed(token, "expected-owner")

    %{
      success: params,
      read_grants: ["crm.find_person"],
      expected: %{"person_id" => params.person_id, "owner_id" => "expected-owner"}
    }
  end

  defp person(token), do: %{person_id: create(token, "crm.add_person", %{}, "person_id")}

  defp claimed(token, subject) do
    params = person(token)
    owner = EhosContract.Auth.Testing.credential(subject, ["crm.claim_person_ownership"])
    accepted(command(owner, "crm.claim_person_ownership", params))
    params
  end

  defp employee(token) do
    company = create(token, "crm.add_company", %{name: "Example"}, "company_id")
    person = create(token, "crm.add_person", %{company_id: company}, "person_id")
    {company, person}
  end

  defp selection(token, company, person) do
    params = %{company_id: company, candidate_id: person}
    %{company_id: company, person_id: person, expected_revision: revision(token, params)}
  end

  defp clear(token, company),
    do: %{company_id: company, expected_revision: revision(token, %{company_id: company})}

  defp revision(token, params),
    do: row(query(token, "crm.find_company_main_contact", params))["revision"]
end

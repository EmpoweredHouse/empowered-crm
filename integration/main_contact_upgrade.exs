# Run each phase on the release named in docs/operations.md, on one disposable database.
ExUnit.start()

defmodule Crm.MainContactUpgradeTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias EhosContract.{Subscription, SubscriptionRecord}

  @key "crm.companies:read_model:company_main_contacts"

  test "a populated upgrade and an old writer window require ordered replay" do
    assert "crm_testgro73rollback" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    run(System.argv(), member("upgrade"))
  end

  defp run(["populate"], token) do
    assert Repo.aggregate(EhosContract.Event, :count) == 0
    company = create(token, "crm.add_company", %{}, "company_id")
    create(token, "crm.add_person", %{company_id: company}, "person_id")
  end

  defp run(["upgrade"], token) do
    company = company_id(token)
    [%{"person_id" => person}] = rows(query(token, "crm.list_people", %{}))
    register_running()
    assert contact(token, company) == nil
    rebuild()
    assert %{"person_id" => nil} = contact(token, company)

    params = %{company_id: company, candidate_id: person}
    revision = row(query(token, "crm.find_company_main_contact", params))["revision"]
    select = %{company_id: company, person_id: person, expected_revision: revision}
    accepted(command(token, "crm.select_main_contact", select))
    assert contact(token, company)["person_id"] == person
  end

  # The old release can still write a person even though it cannot fold this company.
  defp run(["old-writer"], token) do
    company = company_id(token)

    assert_raise ArgumentError, ~r/crm\.companies\.main_contact_selected/, fn ->
      command(token, "crm.edit_company", %{company_id: company, name: "Synthetic"})
    end

    [%{"person_id" => person}] = rows(query(token, "crm.list_people", %{}))
    accepted(command(token, "crm.delete_person", %{person_id: person}))
  end

  defp run(["recover"], token) do
    company = company_id(token)
    [%{"person_id" => person}] = rows(query(token, "crm.list_people", %{in_trash: true}))
    register_running()
    assert contact(token, company)["person_id"] == person
    rebuild()
    assert %{"person_id" => nil} = recovered = contact(token, company)
    rebuild()
    assert contact(token, company) == recovered
  end

  defp company_id(token) do
    [%{"company_id" => company}] = rows(query(token, "crm.list_companies", %{}))
    company
  end

  defp contact(token, company),
    do: row(query(token, "crm.find_company_main_contact", %{company_id: company}))

  defp register_running do
    Subscription.register!(Repo)
    assert Repo.get!(SubscriptionRecord, @key).status == "running"
  end

  defp rebuild do
    assert :ok = Subscription.rebuild(Repo, @key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
    assert Repo.get!(SubscriptionRecord, @key).status == "running"
  end
end

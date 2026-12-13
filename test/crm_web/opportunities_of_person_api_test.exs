defmodule CrmWeb.OpportunitiesOfPersonApiTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing

  @query "crm.opportunities_of_person"
  @grants ~w(crm.opportunities_of_person crm.list_people crm.find_person crm.list_opportunities crm.find_opportunity)

  test "only an active point of contact sees the relationship after reassignment" do
    token = member("viewer")
    company = create(token, "crm.add_company", %{name: "Studio"}, "company_id")

    [a, b] =
      for first <- ["Lee", "Sam"],
          do:
            create(
              token,
              "crm.add_person",
              %{company_id: company, name: %{first_name: first}},
              "person_id"
            )

    create(token, "crm.create_opportunity", %{company_id: company}, "opportunity_id")

    id =
      create(
        token,
        "crm.create_opportunity",
        %{company_id: company, point_of_contact_id: a},
        "opportunity_id"
      )

    expected = [%{"name" => nil, "stage" => "new", "opportunity_id" => id}]
    assert rows(query(token, @query, %{person_id: a})) == expected
    assert rows(query(token, @query, %{person_id: b})) == []

    accepted(
      command(token, "crm.edit_opportunity", %{opportunity_id: id, point_of_contact_id: b})
    )

    assert rows(query(token, @query, %{person_id: a})) == []
    assert rows(query(token, @query, %{person_id: b})) == expected
    accepted(command(token, "crm.delete_opportunity", %{opportunity_id: id}))
    assert rows(query(token, @query, %{person_id: b})) == []
    accepted(command(token, "crm.restore_opportunity", %{opportunity_id: id}))
    accepted(command(token, "crm.delete_person", %{person_id: b}))
    assert rows(query(token, @query, %{person_id: b})) == []
    accepted(command(token, "crm.restore_person", %{person_id: b}))
    assert rows(query(token, @query, %{person_id: b})) == expected

    {:ok, _} =
      EhosContract.erase(:person, b,
        actor: EhosContract.Actor.reaction(:effect, :erase_destroyed_person)
      )

    assert rows(query(token, @query, %{person_id: b})) == []
  end

  test "each grant must be unrestricted even for an unknown person" do
    params = %{person_id: "unknown"}
    assert get(build_conn(), "/api/queries/" <> @query, params).status == 401
    assert query(Testing.credential("viewer", @grants), @query, %{}).status == 422

    for grant <- @grants do
      assert query(Testing.credential("viewer", @grants -- [grant]), @query, params).status == 403
      scope = %{grant => %{"person_id" => ["unknown"]}}
      assert query(Testing.credential("viewer", @grants, scope), @query, params).status == 403
    end

    assert {:error, "not_allowed"} =
             Crm.Workflows.Calls.query(@query, %{"person_id" => "unknown"})
  end

  test "all stages page by name, ID and finally unnamed deals without appending events" do
    token = member("viewer")
    id = create(token, "crm.add_person", %{name: %{first_name: "Mika"}}, "person_id")
    stages = ~w(new screening meeting proposal customer)

    deals =
      for i <- 1..27 do
        name =
          cond do
            i == 1 -> nil
            i == 27 -> "Alpha"
            true -> "Beta"
          end

        stage = Enum.at(stages, rem(i, 5))

        params =
          %{point_of_contact_id: id, stage: stage, name: name} |> CrmWeb.ContractCall.encode()

        key = create(token, "crm.create_opportunity", params, "opportunity_id")
        %{"opportunity_id" => key, "stage" => stage, "name" => name}
      end

    sorted = Enum.sort_by(deals, &{is_nil(&1["name"]), &1["name"], &1["opportunity_id"]})
    count = Crm.Repo.aggregate(EhosContract.Event, :count)
    read = fn page -> rows(query(token, @query, %{person_id: id, page: page})) end
    assert rows(query(token, @query, %{person_id: id})) == Enum.take(sorted, 25)
    assert read.(1) == Enum.take(sorted, 25)
    assert read.(2) == Enum.drop(sorted, 25)
    for page <- [-1, 0, 1000, 1001], do: assert(read.(page) == [])
    assert query(token, @query, %{person_id: id, page: "bad"}).status == 422
    assert count == Crm.Repo.aggregate(EhosContract.Event, :count)
  end

  test "record IDs do not reach request or SQL logs, even for an active target" do
    token = member("anna")
    id = create(token, "crm.add_person", %{name: %{first_name: "Customer"}}, "person_id")
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        assert query(token, @query, %{person_id: id}).query_string == ""
        assert query(token, @query, %{person_id: "private-marker"}).query_string == ""
      end)

    assert log =~ "ehos_contract_auth_decisions"
    leaked = String.contains?(log, [id, "private-marker"])
    refute leaked
  end
end

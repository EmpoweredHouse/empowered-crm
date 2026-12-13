defmodule CrmWeb.LastContactsApiTest do
  use CrmWeb.ApiCase
  alias EhosContract.Auth.Testing

  @grants ~w(crm.last_contacts crm.list_people crm.find_person crm.list_companies crm.find_company)
  test "repeated IDs preserve order and a bad or invisible target refuses the whole batch" do
    anna = member("anna")
    a = create(anna, "crm.add_company", %{name: "First"}, "company_id")
    b = create(anna, "crm.add_company", %{name: "Second"}, "company_id")
    p = create(anna, "crm.add_person", %{name: %{first_name: "Customer"}}, "person_id")

    assert rows(read(anna, [b, a])) ==
             Enum.map(
               [b, a],
               &%{"record_id" => &1, "freshness" => "unavailable", "last_contact_at" => nil}
             )

    for ids <- [[a, a], [a, p], [a, "unknown"], [a, " "], Enum.map(1..101, &to_string/1)] do
      conn = read(anna, ids)
      assert conn.status == 422 or rows(conn) == []
    end

    accepted(command(anna, "crm.delete_company", %{company_id: a}))
    assert rows(read(anna, [a, b])) == []
    accepted(command(anna, "crm.restore_company", %{company_id: a}))
    assert length(rows(read(anna, [a, b]))) == 2
  end

  test "directory authority cannot be widened through a scoped credential" do
    a = create(member("anna"), "crm.add_company", %{name: "First"}, "company_id")

    for grant <- ~w(crm.list_companies crm.find_company) do
      assert rows(read(Testing.credential("ben", @grants -- [grant]), [a])) == []

      assert rows(
               read(Testing.credential("ben", @grants, %{grant => %{"company_id" => [a]}}), [a])
             ) == []
    end

    assert read(
             Testing.credential("ben", @grants, %{"crm.last_contacts" => %{"record_id" => [a]}}),
             [a]
           ).status == 403
  end

  test "record IDs do not reach request or SQL logs, even for an active target" do
    token = member("anna")
    id = create(token, "crm.add_company", %{name: "Customer"}, "company_id")
    modules = [Phoenix.Logger, Ecto.Adapters.SQL]
    previous = Logger.get_module_level(modules)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(modules, :debug)

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        assert read(token, [id]).query_string == ""
        assert read(token, ["private-marker"]).query_string == ""
      end)

    assert log =~ "ehos_contract_auth_decisions"
    leaked = String.contains?(log, [id, "private-marker"])
    refute leaked
  end

  test "missing, ambiguous and nested parameters cannot broaden a request" do
    token = member("anna")

    for params <- [
          "kind=person",
          "record_ids=x",
          "kind=company&kind=person&record_ids=x",
          "kind=person&record_ids=x&record_ids[]=y"
        ] do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> get("/api/queries/crm.last_contacts?" <> params)

      assert conn.status == 422
    end
  end

  defp read(token, ids) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> get(
      "/api/queries/crm.last_contacts?kind=company&" <>
        URI.encode_query(Enum.map(ids, &{"record_ids", &1}))
    )
  end
end

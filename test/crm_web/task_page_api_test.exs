defmodule CrmWeb.TaskPageApiTest do
  use CrmWeb.ApiCase
  import ExUnit.CaptureLog
  @name "crm.page_tasks"
  @grants ~w(crm.page_tasks crm.list_tasks crm.find_task)

  test "a page requires three direct unrestricted grants, including for administrators" do
    assert get(build_conn(), "/api/queries/crm.page_tasks").status == 401
    assert %{"total" => 0, "page_size" => 25} = row(query(credential("ben", @grants), @name, %{}))

    for grant <- @grants do
      assert query(credential("admin", ["crm.add_company" | @grants -- [grant]]), @name, %{}).status ==
               403

      assert query(credential("ben", @grants, %{grant => %{"task_id" => ["one"]}}), @name, %{}).status ==
               403
    end

    assert query(credential("ben", @grants, %{}, act: %{"sub" => "agent"}), @name, %{}).status ==
             403
  end

  test "the codec carries complete counts, precision and safe page bounds" do
    token = member("ben")
    at = "2026-03-29T22:00:00.123456Z"

    id =
      create(
        token,
        "crm.create_task",
        %{title: "Read", due_at: at, due_kind: "instant"},
        "task_id"
      )

    assert %{
             "items" => [%{"task_id" => ^id, "due_at" => ^at}],
             "total" => 1,
             "restricted_items" => []
           } = row(query(token, @name, %{}))

    assert %{"items" => [], "total" => 1} =
             row(query(token, @name, %{page: 1000, page_size: 100}))

    for p <- [
          %{page: 0},
          %{page: 1001},
          %{page_size: 0},
          %{page_size: 101},
          %{q: String.duplicate("ą", 65)}
        ] do
      assert json_response(query(token, @name, p), 200) == %{"row" => nil}
    end

    for p <- [
          %{view: "other"},
          %{status: "other"},
          %{sort: "body"},
          %{dir: "reverse"},
          %{in_trash: "1"}
        ] do
      assert query(token, @name, p).status == 422
    end

    assert %{"total" => 0} = row(query(token, @name, %{q: String.duplicate("ą", 64)}))
  end

  test "every link needs its own grants and an existing target" do
    writer = member("writer")
    id = create(writer, "crm.create_task", %{title: "Follow up", assignee_id: "ben"}, "task_id")
    person = create(writer, "crm.add_person", %{name: %{first_name: "Test"}}, "person_id")
    company = create(writer, "crm.add_company", %{name: "Example"}, "company_id")
    accepted(command(writer, "crm.link_task", %{task_id: id, person_id: person}))
    accepted(command(writer, "crm.link_task", %{task_id: id, company_id: company}))
    links = ~w(crm.list_people crm.find_person crm.list_companies crm.find_company)

    for grant <- links do
      assert row(query(credential("ben", @grants ++ (links -- [grant])), @name, %{})) == nil
    end

    token = credential("ben", @grants ++ links)
    assert %{"mine_count" => 1, "total" => 1} = row(query(token, @name, %{}))
    accepted(command(writer, "crm.link_task", %{task_id: id, company_id: "missing"}))
    assert row(query(token, @name, %{})) == nil
    accepted(command(writer, "crm.unlink_task", %{task_id: id, company_id: "missing"}))
    assert %{"total" => 1} = row(query(token, @name, %{}))
  end

  test "the endpoint discards raw search text and refuses repeated scalar keys" do
    token = member("ben")

    log =
      capture_log(fn ->
        conn = build_conn() |> put_req_header("authorization", "Bearer " <> token)
        response = get(conn, "/api/queries/crm.page_tasks?q=PrivateSearchTerm")
        assert response.query_string == ""
        assert response.status == 200
        assert get(conn, "/api/queries/crm.page_tasks?page=1&page=2").status == 422
      end)

    refute log =~ "PrivateSearchTerm"
  end
end

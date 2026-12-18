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

  test "linking after destruction leaves unrelated views and full counts available" do
    ben = member("ben")
    carol = member("carol")
    mine = create(ben, "crm.create_task", %{title: "Plan", assignee_id: "ben"}, "task_id")
    trash = create(carol, "crm.create_task", %{title: "Old"}, "task_id")
    accepted(command(carol, "crm.delete_task", %{task_id: trash}))
    company = create(carol, "crm.add_company", %{name: "Former"}, "company_id")
    accepted(command(carol, "crm.delete_company", %{company_id: company}))
    accepted(command(carol, "crm.destroy_company", %{company_id: company}))
    other = create(carol, "crm.create_task", %{title: "Follow up"}, "task_id")
    accepted(command(carol, "crm.link_task", %{task_id: other, company_id: company}))
    before = Crm.Repo.aggregate(EhosContract.Event, :count)

    for _ <- 1..3 do
      assert %{
               "items" => [%{"task_id" => ^mine}],
               "total" => 1,
               "mine_count" => 1,
               "all_count" => 2,
               "unassigned_count" => 1,
               "overdue_count" => 0,
               "done_count" => 0,
               "due_undated_count" => 1,
               "status_todo_count" => 1,
               "restricted_count" => 0
             } =
               row(query(ben, @name, %{view: "mine", page_size: 1}))
    end

    assert %{
             "items" => [%{"task_id" => ^trash}],
             "total" => 1,
             "all_count" => 2,
             "mine_count" => 0
           } = row(query(carol, @name, %{in_trash: true}))

    assert %{"total" => 2, "due_undated_count" => 2, "status_todo_count" => 2} =
             row(query(ben, @name, %{}))

    assert %{
             "items" => [%{"task_id" => ^other}],
             "total" => 1,
             "mine_count" => 0,
             "all_count" => 1
           } = page = row(query(ben, @name, %{q: "Follow"}))

    refute Jason.encode!(page) =~ company
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == before
  end

  test "every linked type needs direct unrestricted coverage even for absent targets" do
    writer = member("writer")
    id = create(writer, "crm.create_task", %{title: "Follow up", assignee_id: "ben"}, "task_id")
    person = create(writer, "crm.add_person", %{name: %{first_name: "Test"}}, "person_id")
    company = create(writer, "crm.add_company", %{name: "Example"}, "company_id")
    accepted(command(writer, "crm.link_task", %{task_id: id, person_id: person}))
    accepted(command(writer, "crm.link_task", %{task_id: id, company_id: company}))

    for link <- [%{company_id: "missing"}, %{person_id: "unknown"}, %{opportunity_id: "absent"}] do
      accepted(command(writer, "crm.link_task", Map.put(link, :task_id, id)))
    end

    links = ~w(crm.list_people crm.find_person crm.list_companies crm.find_company
               crm.list_opportunities crm.find_opportunity)
    grants = @grants ++ links
    token = credential("ben", grants)
    before = Crm.Repo.aggregate(EhosContract.Event, :count)

    for grant <- links do
      assert row(query(credential("ben", grants -- [grant]), @name, %{})) == nil
      scoped = credential("ben", grants, %{grant => %{"record_id" => ["absent"]}})
      assert row(query(scoped, @name, %{})) == nil
    end

    assert %{"mine_count" => 1, "total" => 1, "items" => [%{"task_id" => ^id}]} =
             row(query(token, @name, %{}))

    assert Crm.Repo.aggregate(EhosContract.Event, :count) == before
  end

  test "an incomplete directory withholds counts until replay catches up" do
    token = member("ben")
    id = create(token, "crm.create_task", %{title: "Read"}, "task_id")
    company = create(token, "crm.add_company", %{name: "Example"}, "company_id")
    accepted(command(token, "crm.link_task", %{task_id: id, company_id: company}))
    key = "crm.companies:read_model:companies"
    consumer = EhosContract.Implementations.consumer(key)
    before = Crm.Repo.aggregate(EhosContract.Event, :count)
    EhosContract.Subscription.register!(Crm.Repo, [consumer])
    assert row(query(token, @name, %{})) == nil
    EhosContract.Subscription.register!(Crm.Repo)
    assert %{"total" => 1} = row(query(token, @name, %{}))

    assert [%{status: "stale"}] =
             EhosContract.Subscription.register!(Crm.Repo, [%{consumer | version: "changed"}])

    assert row(query(token, @name, %{})) == nil
    assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
    assert row(query(token, @name, %{})) == nil
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    assert %{"total" => 1, "items" => [%{"task_id" => ^id}]} = row(query(token, @name, %{}))
    assert Crm.Repo.aggregate(EhosContract.Event, :count) == before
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

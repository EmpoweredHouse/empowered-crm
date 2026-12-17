defmodule CrmWeb.TasksLiveTest do
  use CrmWeb.LiveCase

  test "a member creates a task, given to them, and marks it done", %{conn: conn} do
    {:ok, view, _html} = live(signed_in(conn), ~p"/tasks")
    view |> element("#add-task") |> render_click()
    view |> form("#task-form", task: %{title: "Call Brian", due: "2026-11-02"}) |> render_submit()

    [task] = CrmWeb.ContractCall.rows(member(), "crm.list_tasks")
    assert {task.due_at, task.due_kind} == {~U[2026-11-02 00:00:00Z], :calendar_day}
    assert task.assignee_id == "member-tim"
    assert has_element?(view, "#task-#{task.task_id}")

    view |> element("#complete-#{task.task_id}") |> render_click()
    refute has_element?(view, "#complete-#{task.task_id}")
  end

  test "the table shows only the member's own tasks when asked", %{conn: conn} do
    mine = given("crm.create_task", %{title: "Mine", assignee_id: "member-tim"}, :task_id)
    theirs = given("crm.create_task", %{title: "Theirs", assignee_id: "member-ann"}, :task_id)

    {:ok, view, _html} = live(signed_in(conn), ~p"/tasks?mine=true")
    assert has_element?(view, "#task-#{mine}")
    refute has_element?(view, "#task-#{theirs}")
  end

  test "a task's page moves its status and links it to a person", %{conn: conn} do
    person = given("crm.add_person", %{name: %{first_name: "Brian"}}, :person_id)
    task = given("crm.create_task", %{title: "Call Brian"}, :task_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/tasks/#{task}")

    view |> form("#task-status-form", %{status: "in_progress"}) |> render_change()
    assert view |> element("#task-status") |> render() =~ "In progress"

    view |> form("#link-form", %{record: "person:#{person}"}) |> render_submit()
    assert has_element?(view, "#linked-person-#{person}")
  end

  test "a task added on a person's page is linked to them", %{conn: conn} do
    person = given("crm.add_person", %{name: %{first_name: "Brian"}}, :person_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/people/#{person}")

    view |> element("#tab-tasks") |> render_click()
    view |> form("#add-task", task: %{title: "Call Brian", due: "2026-12-18"}) |> render_submit()

    assert [%{due_kind: :calendar_day, due_at: ~U[2026-12-18 00:00:00Z]}] =
             CrmWeb.ContractCall.rows(member(), "crm.list_tasks")

    assert view |> element("#record-tasks") |> render() =~ "Call Brian"
  end

  test "a title edit keeps the exact pair, and only a blank deadline clears it", %{conn: conn} do
    for {kind, at} <- [
          {:calendar_day, ~U[2026-12-18 00:00:00Z]},
          {:instant, ~U[2026-12-18 13:30:00.123456Z]},
          {nil, ~U[2026-12-18 14:30:00.000001Z]},
          {nil, ~U[2026-12-18 00:00:00.000Z]}
        ] do
      id = given("crm.create_task", %{title: "Call", due_kind: kind, due_at: at}, :task_id)
      {:ok, view, html} = live(signed_in(conn), ~p"/tasks/#{id}")
      assert html =~ "Unconfirmed date" == (kind == nil and at.hour == 0)
      view |> element("#edit-task") |> render_click()
      view |> form("#task-form", task: %{title: "Call tomorrow"}) |> render_submit()
      assert %{title: "Call tomorrow", due_kind: ^kind, due_at: ^at} = find_task(id)

      view |> element("#edit-task") |> render_click()

      for bad <- ["2026-02-31", "2026-03-29T02:30:00", "2026-10-25T02:30:00"] do
        assert view |> form("#task-form", task: %{due: bad}) |> render_submit() =~ "Enter a date"
        assert %{due_kind: ^kind, due_at: ^at} = find_task(id)
      end

      view |> form("#task-form", task: %{due: ""}) |> render_submit()
      assert %{due_kind: nil, due_at: nil} = find_task(id)
    end
  end

  test "a changed deadline gets a kind and a lost edit response reuses the original key", %{
    conn: conn
  } do
    id = given("crm.create_task", %{title: "Call"}, :task_id)
    {:ok, view, _} = live(signed_in(conn), ~p"/tasks/#{id}")
    view |> element("#edit-task") |> render_click()
    view |> form("#task-form", task: %{due: "2026-12-18"}) |> render_submit()
    assert %{due_kind: :calendar_day} = find_task(id)
    view |> element("#edit-task") |> render_click()

    [token] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#task-form input[type=hidden]")
      |> LazyHTML.attribute("value")

    params = %{
      "task" => %{"submission" => token, "title" => "Call", "due" => "2026-12-18T14:30:00+01:00"}
    }

    before = Crm.Repo.aggregate("ehos_contract_events", :count)
    render_submit(view, "save", params)
    {:ok, recovered, _} = live(signed_in(conn), ~p"/tasks/#{id}")
    render_change(recovered, "draft", params)
    recovered |> form("#task-form") |> render_submit()
    assert Crm.Repo.aggregate("ehos_contract_events", :count) == before + 1
    assert %{due_kind: :instant, due_at: ~U[2026-12-18 13:30:00Z]} = find_task(id)
  end

  test "on reconnect a lost creation receipt cannot duplicate the task", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), ~p"/tasks")
    view |> element("#add-task") |> render_click()

    [token] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#task-form input[type=hidden]")
      |> LazyHTML.attribute("value")

    params = %{"task" => %{"submission" => token, "title" => "Call", "due" => "2026-12-18"}}
    render_submit(view, "add", params)
    {:ok, recovered, _} = live(signed_in(conn), ~p"/tasks")
    render_change(recovered, "draft", params)
    recovered |> form("#task-form") |> render_submit()
    assert [%{due_kind: :calendar_day}] = CrmWeb.ContractCall.rows(member(), "crm.list_tasks")
  end

  test "the default task table keeps the effective order of mixed dates", %{conn: conn} do
    day =
      given(
        "crm.create_task",
        %{due_kind: :calendar_day, due_at: "2026-12-18T00:00:00Z"},
        :task_id
      )

    early =
      given("crm.create_task", %{due_kind: :instant, due_at: "2026-12-18T13:30:00Z"}, :task_id)

    none = given("crm.create_task", %{title: "Undated"}, :task_id)
    {:ok, _, html} = live(signed_in(conn), ~p"/tasks")

    assert html
           |> LazyHTML.from_document()
           |> LazyHTML.query("#tasks tr")
           |> LazyHTML.attribute("id") ==
             Enum.map([early, day, none], &"task-#{&1}")
  end

  defp find_task(id), do: CrmWeb.ContractCall.row(member(), "crm.find_task", %{task_id: id})

  defp member, do: EhosContract.Actor.credential("member-tim", member_capabilities())
end

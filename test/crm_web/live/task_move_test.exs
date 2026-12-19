defmodule CrmWeb.TaskMoveTest do
  use CrmWeb.LiveCase
  alias CrmWeb.ContractCall
  alias EhosContract.{Key, Store}

  test "a stale board action refreshes after a round trip, without replacing the displayed marker",
       %{conn: conn} do
    id = given("crm.create_task", %{status: :in_progress, assignee_id: "ben"}, :task_id)
    {:ok, view, _} = live(signed_in(conn, "ben"), "/tasks?layout=board&view=mine")
    given_as("anna", "crm.change_task_status", %{task_id: id, status: :done})
    given_as("anna", "crm.change_task_status", %{task_id: id, status: :in_progress})
    before = stream(id)
    view |> element("#complete-#{id}") |> render_click()
    assert has_element?(view, "#flash-error", "status has changed")
    assert has_element?(view, "#column-in_progress #card-#{id}")
    assert stream(id) == before
    view |> element("#complete-#{id}") |> render_click()
    assert has_element?(view, "#column-done #card-#{id}")
    assert has_element?(view, "#tasks-mine", "My Tasks 1")
    assert has_element?(view, "#move-#{id}-in_progress", "Reopen to In Progress")
    refute has_element?(view, "#move-#{id}-todo")
  end

  test "a protected submission refuses a changed destination, subject, denied grant or wrong detail",
       %{conn: conn} do
    id = given("crm.create_task", %{}, :task_id)
    other = given("crm.create_task", %{}, :task_id)
    {:ok, view, _} = live(signed_in(conn, "ben"), ~p"/tasks/#{id}")

    [token] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#complete-#{id}")
      |> LazyHTML.attribute("phx-value-submission")

    before = stream(id)

    for {subject, task, status, missing} <- [
          {"ben", id, "in_progress", []},
          {"anna", id, "done", []},
          {"ben", other, "done", []},
          {"ben", id, "done", ["crm.change_task_status"]}
        ] do
      {:ok, retry, _} = live(signed_in(conn, subject, without(missing)), ~p"/tasks/#{task}")
      if missing != [], do: refute(has_element?(retry, "[data-task-actions]"))
      render_click(retry, "move_task", %{"submission" => token, "status" => status})
      assert has_element?(retry, "#flash-error")
      refute has_element?(retry, "#flash-info")
      assert stream(id) == before
      assert length(stream(other)) == 1
    end
  end

  test "retry can confirm a completed card that left the filtered board", %{conn: conn} do
    id = given("crm.create_task", %{}, :task_id)
    path = "/tasks?layout=board&status=todo"
    {:ok, view, _} = live(signed_in(conn), path)

    [token] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#complete-#{id}")
      |> LazyHTML.attribute("phx-value-submission")

    view |> element("#complete-#{id}") |> render_click()
    before = stream(id)
    {:ok, retry, _} = live(signed_in(conn), path)
    refute has_element?(retry, "#card-#{id}")
    render_click(retry, "move_task", %{"submission" => token, "status" => "done"})
    assert has_element?(retry, "#flash-info", "Earlier status change confirmed")
    assert stream(id) == before
  end

  test "a lost response confirms the original effect only, even after a later move" do
    actor = EhosContract.Actor.credential("anna", member_capabilities())
    id = given("crm.create_task", %{}, :task_id)
    marker = hd(stream(id)).id
    key = Ecto.UUID.generate()
    input = %{task_id: id, status: :done, expected_status_event_id: marker}
    move = "crm.change_task_status"
    assert {:ok, first} = ContractCall.command(actor, move, input, key)
    given_as("ben", move, %{task_id: id, status: :todo})
    before = stream(id)
    assert {:ok, %{duplicate: true} = retry} = ContractCall.command(actor, move, input, key)
    assert retry.events == first.events

    for changed <- [
          %{input | status: :in_progress},
          %{input | task_id: "other"},
          %{input | expected_status_event_id: List.last(before).id}
        ] do
      assert {:error, _} = ContractCall.command(actor, move, changed, key)
    end

    assert stream(id) == before
  end

  test "no board controls or IDs appear for restricted assignments or unavailable access", %{
    conn: conn
  } do
    import Ecto.Query, only: [dynamic: 2]
    id = given("crm.create_task", %{title: "Hidden", assignee_id: "ben"}, :task_id)

    options = %{
      view: :mine,
      sort: :due,
      dir: :asc,
      page: 1,
      page_size: 25,
      q: "",
      status: nil,
      trash: false
    }

    page =
      Crm.Tasks.TaskPage.read(
        options,
        "ben",
        Crm.Tasks.Deadline.window(~U[2026-12-19 00:00:00Z]),
        dynamic([_], fragment("'restricted'"))
      )

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn _, "crm.page_tasks", _ -> {:ok, page} end)
    {:ok, view, html} = live(signed_in(conn, "ben"), "/tasks?view=mine&layout=board")
    refute html =~ id
    refute html =~ "Hidden"
    assert has_element?(view, "#restricted-tasks", "Restricted task")

    refute has_element?(
             view,
             "#task-board article, [data-task-actions], #restricted-tasks button"
           )

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn _, "crm.page_tasks", _ -> {:ok, nil} end)
    render_click(view, "retry")
    assert has_element?(view, "#tasks-error")
    refute has_element?(view, "#tasks-summary, #task-board, #restricted-tasks")
  end

  defp stream(id), do: Store.read_stream(Crm.Repo, Key.stream(:task, [id]))
end

defmodule CrmWeb.TasksLiveTest do
  use CrmWeb.LiveCase

  test "a member creates a task, given to them, and marks it done", %{conn: conn} do
    {:ok, view, _html} = live(signed_in(conn), ~p"/tasks")
    view |> element("#add-task") |> render_click()
    view |> form("#task-form", task: %{title: "Call Brian", due: "2026-11-02"}) |> render_submit()

    [task] = CrmWeb.ContractCall.rows(member(), "crm.list_tasks")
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
    view |> form("#add-task", task: %{title: "Call Brian"}) |> render_submit()
    assert view |> element("#record-tasks") |> render() =~ "Call Brian"
  end

  defp member, do: EhosContract.Actor.credential("member-tim", member_capabilities())
end

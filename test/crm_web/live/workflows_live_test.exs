defmodule CrmWeb.WorkflowsLiveTest do
  use CrmWeb.LiveCase

  test "a member creates a workflow, writes its steps and activates it", %{conn: conn} do
    {:ok, view, _html} = live(signed_in(conn), ~p"/workflows")

    {:ok, view, _html} =
      view
      |> form("#workflow-form", %{"workflow" => %{"name" => "Follow up"}})
      |> render_submit()
      |> follow_redirect(signed_in(conn))

    view |> element("#new-draft") |> render_click()
    view |> form("#step-form", step: %{kind: "create_record"}) |> render_change()

    view
    |> form("#step-form",
      step: %{kind: "create_record", capability: "crm.create_task", input: ~s({"title": "Call"})}
    )
    |> render_submit()

    assert view |> element("#steps") |> render() =~ "crm.create_task"
    view |> element("[id^=activate-]") |> render_click()
    assert has_element?(view, "#run-now")
  end

  test "a member who may not write versions sees no draft button", %{conn: conn} do
    w = given("crm.create_workflow", %{name: "Follow up"}, :workflow_id)

    {:ok, view, _html} =
      live(signed_in(conn, "member-ann", without(["crm.draft_version"])), ~p"/workflows/#{w}")

    refute has_element?(view, "#new-draft")
  end
end

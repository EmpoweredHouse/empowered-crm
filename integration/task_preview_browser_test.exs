defmodule CrmWeb.TaskPreviewBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 100_000

  test "list and board preserve selection and an unassigned creation survives a lost reply", %{
    conn: conn
  } do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    id =
      given(
        "crm.create_task",
        %{title: "Review renewal", body: %{markdown: "Review terms"}},
        :task_id
      )

    given("crm.create_task", %{title: "Review alternative"})
    given("crm.create_task", %{title: "Additional task"})
    assert %{failing: []} = EhosContract.Testing.drain()
    cookie = get(signed_in(conn), "/tasks").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/task_preview_test.js", to_string(port), id],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert code == 0, output
    actor = EhosContract.Actor.credential("member-tim", member_capabilities())
    tasks = CrmWeb.ContractCall.rows(actor, "crm.list_tasks")
    assert length(tasks) == 5

    for width <- [390, 1280] do
      title = "Quick #{width}"
      assert [%{assignee_id: nil, due_at: nil}] = Enum.filter(tasks, &(&1.title == title))
    end
  end
end

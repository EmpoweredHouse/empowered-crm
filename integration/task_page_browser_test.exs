defmodule CrmWeb.TaskPageBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000

  test "a member navigates overlapping views by keyboard and pointer", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    given("crm.create_task", %{
      title: "Confirm delivery",
      assignee_id: "ben",
      due_at: "2025-03-30T00:00:00Z",
      due_kind: :calendar_day
    })

    given("crm.create_task", %{title: "Plan the handoff", assignee_id: "ben"})
    given("crm.create_task", %{title: "Review next steps", status: :done})
    cookie = get(signed_in(conn, "ben"), "/tasks").resp_cookies["_crm_key"].value

    {output, status} =
      System.cmd("node", ["integration/task_page_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end

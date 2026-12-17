defmodule CrmWeb.TaskDeadlineBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a member keeps the same deadline across viewer time zones and reconnects", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    id =
      given(
        "crm.create_task",
        %{
          title: "Confirm delivery",
          due_kind: :instant,
          due_at: "2026-12-18T14:30:00.123456+01:00"
        },
        :task_id
      )

    given("crm.create_task", %{title: "Unverified deadline", due_at: "2026-12-18T00:00:00Z"})
    company = given("crm.add_company", %{name: "Renewals"}, :company_id)
    cookie = get(signed_in(conn), "/tasks").resp_cookies["_crm_key"].value

    {output, status} =
      System.cmd("node", ["integration/task_deadline_test.js", to_string(port), id, company],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end

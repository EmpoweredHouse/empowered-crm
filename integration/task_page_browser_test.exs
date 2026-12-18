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
    company = given("crm.add_company", %{name: "Former"}, :company_id)
    given("crm.delete_company", %{company_id: company})
    given("crm.destroy_company", %{company_id: company})
    other = given("crm.create_task", %{title: "Review next steps", status: :done}, :task_id)
    given("crm.link_task", %{task_id: other, company_id: company})
    cookie = get(signed_in(conn, "ben"), "/tasks").resp_cookies["_crm_key"].value

    {output, status} =
      System.cmd("node", ["integration/task_page_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end

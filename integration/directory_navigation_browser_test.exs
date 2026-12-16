defmodule CrmWeb.DirectoryNavigationBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 180_000

  test "return from a filtered record in Chromium", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    for _ <- 1..47 do
      company = given("crm.add_company", %{name: "Twin Works"}, :company_id)

      given("crm.set_company_icp", %{
        company_id: company,
        icp: true,
        expected_revision: 0,
        expected_lifecycle_revision: 0
      })

      given("crm.add_person", %{name: %{first_name: "Twin"}, job_title: "Designer"})
    end

    cookie = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, status} =
      System.cmd("node", ["integration/directory_navigation_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end

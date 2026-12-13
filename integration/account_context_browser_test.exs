defmodule CrmWeb.AccountContextBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000
  test "keyboard and pointer editing at both widths", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    id = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
    session = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/account_context_test.js", to_string(port), id],
        env: [{"ACCOUNT_SESSION", session}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end

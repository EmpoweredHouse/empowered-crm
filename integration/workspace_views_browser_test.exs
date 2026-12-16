defmodule CrmWeb.WorkspaceViewsBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000
  test "publish, reopen, repair a stale display and withdraw by keyboard and pointer", %{
    conn: conn
  } do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    given("crm.add_company", %{name: "Orchid Studio"})
    given("crm.add_person", %{name: %{first_name: "Mira"}})

    session = fn subject ->
      get(signed_in(conn, subject), "/companies").resp_cookies["_crm_key"].value
    end

    {output, code} =
      System.cmd("node", ["integration/workspace_views_test.js", to_string(port)],
        env: [{"AUTHOR_SESSION", session.("anna")}, {"VIEWER_SESSION", session.("ben")}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end

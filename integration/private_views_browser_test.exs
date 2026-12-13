defmodule CrmWeb.PrivateViewsBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a signed-in member saves and reopens private views on desktop and mobile", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    id = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)
    given("crm.add_company", %{name: "Harbor Works"})
    given("crm.add_person", %{name: %{first_name: "Mira"}, company_id: id})
    given("crm.add_person", %{name: %{first_name: "Eli"}})

    limited =
      get(signed_in(conn, "member-tim", without(["crm.page_companies"])), "/people").resp_cookies[
        "_crm_key"
      ].value

    cookie = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/private_views_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}, {"LIMITED_SESSION", limited}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end

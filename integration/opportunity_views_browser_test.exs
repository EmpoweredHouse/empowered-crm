defmodule CrmWeb.OpportunityViewsBrowserTest do
  use CrmWeb.LiveCase
  @moduletag timeout: 120_000
  test "a shared pipeline view refreshes and fails closed on restricted access", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    company = given("crm.add_company", %{name: "Orchid Studio"}, :company_id)

    given("crm.create_opportunity", %{
      name: "Spring renewal",
      company_id: company,
      stage: :proposal
    })

    given("crm.create_opportunity", %{name: "Studio expansion", company_id: company, stage: :new})

    session = fn subject, grants ->
      get(signed_in(conn, subject, grants), "/opportunities").resp_cookies["_crm_key"].value
    end

    {output, code} =
      System.cmd("node", ["integration/opportunity_views_test.js", to_string(port)],
        env: [
          {"AUTHOR_SESSION", session.("anna", member_capabilities())},
          {"VIEWER_SESSION", session.("ben", member_capabilities())},
          {"DENIED_SESSION", session.("ben", without(["crm.find_company"]))}
        ],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end

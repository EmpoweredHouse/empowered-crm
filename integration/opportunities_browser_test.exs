defmodule CrmWeb.OpportunitiesBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a member scrolls the opportunities table and returns from preview on phone and desktop",
       %{conn: conn} do
    Hammox.stub(Crm.Explanations.RuntimeMock, :settings, fn ->
      {~U[2028-02-29 12:00:00.000000Z],
       [
         installation: "test",
         issuer: "one",
         keys: "one:" <> Base.encode64(:crypto.hash(:sha256, "fixture")),
         redacted: true
       ]}
    end)

    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    id = given("crm.create_opportunity", %{name: "Pilot renewal"}, :opportunity_id)
    given("crm.create_opportunity", %{name: "Other deal"})

    restricted = signed_in(conn, "member-ann", without(["crm.list_opportunities"]))

    {output, code} =
      System.cmd("node", ["integration/opportunities_test.js", to_string(port), id],
        env: [{"FULL_SESSION", cookie(signed_in(conn))}, {"LIMITED_SESSION", cookie(restricted)}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end

  defp cookie(conn), do: get(conn, "/companies").resp_cookies["_crm_key"].value
end

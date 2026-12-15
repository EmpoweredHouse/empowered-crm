defmodule CrmWeb.ExplanationBrowserTest do
  use CrmWeb.LiveCase

  @moduletag timeout: 120_000

  test "a reader copies and replays a private reference on desktop and mobile", %{conn: conn} do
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

    fixture =
      Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader"))

    metric = fixture.expected["metric_id"]
    p = fixture.success

    given("crm.publish_workspace_view", %{
      kind: "company",
      definition:
        ~s|{"columns":["name","metric:#{metric}"],"dir":"asc","filter":null,"sort":"name","version":1}|
    })

    {opportunity, _, set} = CrmWeb.ExplanationExamples.opportunity()
    set.(2, 0)
    cookie = get(signed_in(conn), "/companies").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd(
        "node",
        ["integration/explanation_test.js", to_string(port), p.company_id, metric, opportunity],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert code == 0, output
  end
end

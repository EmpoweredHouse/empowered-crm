defmodule CrmWeb.FormulaAdviceBrowserTest do
  use CrmWeb.LiveCase

  @tag timeout: 120_000
  test "desktop and narrow Settings copy an editable synthetic suggestion", %{conn: conn} do
    pid =
      start_supervised!(
        {Bandit, plug: CrmWeb.Endpoint, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    id = Ecto.UUID.generate()

    given("crm.define_metric", %{
      metric_id: id,
      definition: %{
        key: "bookings",
        name: "Bookings",
        meaning: "Confirmed sales",
        abbreviation: "BKG",
        record_kind: "company",
        output_type: "money",
        mode: "formula",
        read_scope: "explicit_grants",
        aggregation: "sum",
        surfaces: ["table"]
      }
    })

    Hammox.expect(Crm.Metrics.DraftingMock, :suggest, 2, fn _, check ->
      assert check.()

      {:ok,
       Jason.encode!(%{
         expression: [
           %{unit: "EUR/month", value: "20000"},
           %{unit: "month", value: "3"},
           %{op: "*"}
         ],
         a: nil,
         b: nil,
         questions: ["Should the term be capped?"]
       })}
    end)

    cookie =
      get(signed_in(conn), "/settings/accounts?section=metrics").resp_cookies["_crm_key"].value

    {output, code} =
      System.cmd("node", ["integration/formula_advice_test.js", to_string(port)],
        env: [{"FULL_SESSION", cookie}],
        stderr_to_stdout: true
      )

    assert code == 0, output
    assert Crm.Metrics.Timeline.package(Crm.Metrics.Timeline.get(id), 1) == nil
  end
end

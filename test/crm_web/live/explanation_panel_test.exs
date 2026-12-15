defmodule CrmWeb.ExplanationPanelTest do
  use CrmWeb.LiveCase
  alias Crm.DeclarationFixtures, as: Fixtures

  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
  <gesmes:subject>Reference rates</gesmes:subject><gesmes:Sender><gesmes:name>European Central Bank</gesmes:name></gesmes:Sender>
  <Cube><Cube time='2025-12-30'>
  <Cube currency='USD' rate='1.25'/>
  <Cube currency='PLN' rate='4.3000'/>
  </Cube></Cube></gesmes:Envelope>
  """

  setup do
    Hammox.stub(Crm.Explanations.RuntimeMock, :settings, fn ->
      {~U[2028-02-29 12:00:00.000000Z],
       [
         installation: "test",
         issuer: "one",
         keys: "one:" <> Base.encode64(:crypto.hash(:sha256, "fixture")),
         redacted: true
       ]}
    end)

    :ok
  end

  test "a correction leaves the original calculation available only to its reader", %{conn: conn} do
    draft = Fixtures.requests("save_metric_formula", nil).success
    activate(draft)
    [field] = Crm.Metrics.Package.ids(draft.formula_json)
    id = given("crm.add_company", %{}, :company_id)

    set = fn n, r ->
      given("crm.set_company_custom_value", %{
        company_id: id,
        field_id: field,
        expected_field_version: 1,
        expected_lifecycle_revision: 0,
        expected_revision: r,
        value_json: Jason.encode!(%{type: "number", value: n})
      })
    end

    url = "/companies/#{id}"
    signed = signed_in(conn)
    {:ok, v, _} = live(signed, url)
    click(v, "Explain")
    assert has_element?(v, "#calculations-result", "Unknown")
    set.(0, 0)
    click(v, "Current result")
    assert has_element?(v, "#calculations-result", "0 EUR")
    set.(3, 1)
    click(v, "Current result")
    assert has_element?(v, "#calculations-result", "60000 EUR")
    ref = reference(v)

    set.(4, 2)
    click(v, "Current result")
    assert has_element?(v, "#calculations-result", "80000 EUR")
    logs = ExUnit.CaptureLog.capture_log(fn -> replay(v, ref) end)
    refute logs =~ ref
    assert has_element?(v, "#calculations-result", "Historical")
    assert has_element?(v, "#calculations-result", "60000 EUR")
    replay(v, "invalid")
    refute render(v) =~ "60000 EUR"
    assert has_element?(v, "#calculations", "Unavailable")
    click(v, "Current result")
    assert has_element?(v, "#calculations-result", "80000 EUR")
    {:ok, other, _} = live(signed_in(conn, "other"), url)
    refute has_element?(other, "#calculations-result")
    click(other, "Explain")
    replay(other, ref)
    refute has_element?(other, "#calculations-result")

    restricted = signed_in(conn, "member-tim", without(["crm.find_custom_field"]))
    swap_session(v, restricted)
    refute has_element?(v, "#calculations-result")
    refute has_element?(v, "#calculations button", "Explain")
    swap_session(v, signed)
    click(v, "Explain")
    replay(v, ref)
    assert has_element?(v, "#calculations-result", "60000 EUR")

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    send_update_check(v)
    refute has_element?(v, "#calculations-result")
  end

  test "booking explanation requires a separate grant and clears on expiry", %{conn: conn} do
    p = Fixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader")).success
    path = "/companies/#{p.company_id}"
    {:ok, v, _} = live(signed_in(conn), path)
    click(v, "Explain")
    assert has_element?(v, "#calculations-result", "80000 PLN")
    assert has_element?(v, "#calculations-result", "2029-02-28")
    ref = reference(v)

    replay(v, ref)

    Hammox.stub(Crm.Explanations.RuntimeMock, :settings, fn ->
      {~U[2029-02-28 12:00:00.000000Z],
       [
         installation: "test",
         issuer: "one",
         keys: "one:" <> Base.encode64(:crypto.hash(:sha256, "fixture")),
         redacted: true
       ]}
    end)

    send_update_check(v)
    refute has_element?(v, "#calculations-result")

    {:ok, limited, _} =
      live(signed_in(conn, "limited", without(["crm.explain_company_abv"])), path)

    refute has_element?(limited, "#calculations button", "Explain")
    assert has_element?(limited, "#company-orders")
  end

  test "opportunity arithmetic errors recover without granting history", %{conn: conn} do
    id = given("crm.create_opportunity", %{}, :opportunity_id)

    field =
      given(
        "crm.define_custom_field",
        %{
          field_id: Ecto.UUID.generate(),
          record_kind: "opportunity",
          field_type: "number",
          key: "amount_input",
          name: "Amount input",
          read_scope: "explicit_grants",
          edit_scope: "explicit_grants",
          constraints: "{}"
        },
        :field_id
      )

    definition = %{
      key: "scenario",
      name: "Scenario",
      abbreviation: "SCN",
      meaning: "Scenario output",
      record_kind: "opportunity",
      output_type: "number",
      mode: "formula",
      read_scope: "explicit_grants",
      aggregation: "none",
      surfaces: ["detail"]
    }

    metric =
      given(
        "crm.define_metric",
        %{metric_id: Ecto.UUID.generate(), definition: definition},
        :metric_id
      )

    root = %{op: "/", args: [%{unit: "ratio", value: "1"}, %{ref: "amount"}]}

    package = %{
      format: "v1",
      evaluator: 1,
      expression_version: 1,
      unit: "ratio",
      bindings: %{amount: %{unit: "ratio", version: 1, field_id: field}},
      parameters: %{},
      expression: Jason.encode!(%{format: "v1", root: root}),
      cases: [%{date: "2026-03-01", inputs: %{amount: "2"}, expected: "0.5"}]
    }

    activate(%{
      metric_id: metric,
      version: 1,
      expected_revision: 1,
      formula_json: Jason.encode!(package)
    })

    set = fn value, n ->
      given("crm.set_opportunity_custom_value", %{
        opportunity_id: id,
        field_id: field,
        expected_field_version: 1,
        expected_lifecycle_revision: 0,
        expected_revision: n,
        value_json: Jason.encode!(%{type: "number", value: value})
      })
    end

    set.(0, 0)
    signed = signed_in(conn, "limited", without(["crm.opportunity_custom_value_history"]))
    {:ok, v, _} = live(signed, "/opportunities/#{id}")
    click(v, "Explain")
    assert has_element?(v, "#calculations-result", "Calculation error")
    refute has_element?(v, "#calculations-replay")
    set.(2, 1)
    send_update_check(v)
    assert has_element?(v, "#calculations-result", "0.5 ratio")
    assert has_element?(v, "#calculations-result", "1 ÷ 2 = (1/2)")
    given("crm.set_metric_enabled", %{metric_id: metric, expected_revision: 4, enabled: false})
    send_update_check(v)
    refute has_element?(v, "#calculations-result")
  end

  test "missing FX withholds the total and corrected rates preserve the earlier observation", %{
    conn: conn
  } do
    t = CrmWeb.ApiCase.member("reader")
    Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    [line] = Jason.decode!(p.lines_json)["lines"]
    line = %{line | "currency_code" => "EUR", "months" => 3}
    given("crm.confirm_booking", %{p | lines_json: Jason.encode!(%{format: 1, lines: [line]})})
    {:ok, v, _} = live(signed_in(conn), "/companies/#{p.company_id}")
    click(v, "Explain")
    assert has_element?(v, "#calculations-result", "Incomplete")
    assert has_element?(v, "#calculations-result", "Required exchange rate missing")
    assert {:ok, :recorded} = Crm.Reporting.Import.ingest(@xml, ~U[2025-12-30 16:00:00.000000Z])
    click(v, "Current result")
    assert has_element?(v, "#calculations-result", "258000 PLN")
    assert has_element?(v, "#calculations-result", "ECB rates delayed")
    ref = reference(v)

    assert {:ok, :recorded} =
             Crm.Reporting.Import.ingest(
               String.replace(@xml, "4.3000", "4.2000"),
               ~U[2025-12-30 16:00:01.000000Z]
             )

    click(v, "Current result")
    assert has_element?(v, "#calculations-result", "252000 PLN")
    replay(v, ref)
    assert has_element?(v, "#calculations-result", "258000 PLN")
  end

  test "a second page uses the original membership after a withdrawal", %{conn: conn} do
    t = CrmWeb.ApiCase.member("reader")
    Fixtures.requests("find_company_abv", t)
    p = Fixtures.requests("confirm_booking", t).success
    [line] = Jason.decode!(p.lines_json)["lines"]
    lines = for i <- 1..100, do: %{line | "line_id" => to_string(i)}

    given("crm.confirm_booking", %{
      p
      | booking_id: "a",
        lines_json: Jason.encode!(%{format: 1, lines: lines})
    })

    given("crm.confirm_booking", %{p | booking_id: "b"})
    {:ok, v, _} = live(signed_in(conn), "/companies/#{p.company_id}")
    click(v, "Explain")

    withdrawal =
      p
      |> Map.drop([:effective_date, :lines_json])
      |> Map.merge(%{booking_id: "b", expected_revision: 1, reason: "cancelled"})

    given("crm.withdraw_booking", withdrawal)
    click(v, "Next lines")
    assert has_element?(v, "#calculations-result", "Order b")
    refute has_element?(v, "#calculations-result", "Order a")
    click(v, "Current result")
    refute has_element?(v, "#calculations button", "Next lines")
  end

  test "linked scope changes discard evidence and never fall back to direct access", %{conn: conn} do
    f = Fixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader"))
    metric = f.expected["metric_id"]

    json =
      ~s|{"columns":["name","metric:#{metric}"],"dir":"asc","filter":null,"sort":"name","version":1}|

    id =
      given(
        "crm.publish_workspace_view",
        %{kind: "company", definition: json},
        :workspace_view_id
      )

    {:ok, v, _} = live(signed_in(conn), "/companies/#{f.success.company_id}")
    click(v, "Explain")
    direct = reference(v)

    for surface <- [:table, :detail] do
      Phoenix.LiveView.send_update(v.pid, CrmWeb.ExplanationPanel,
        id: "calculations",
        scope: {surface, id, 1, metric}
      )

      refute has_element?(v, "#calculations-result")
      click(v, "Explain")
      assert has_element?(v, "#calculations-result", "80000 PLN")
      replay(v, direct)
      refute has_element?(v, "#calculations-result")
      click(v, "Current result")
    end

    given("crm.revise_workspace_view", %{
      workspace_view_id: id,
      expected_revision: 1,
      definition: json
    })

    send_update_check(v)
    refute has_element?(v, "#calculations-result")
    refute has_element?(v, "#calculations button", "Explain")
  end

  test "the default runtime exposes no controls and leaves the order summary alone", %{conn: conn} do
    Hammox.stub(Crm.Explanations.RuntimeMock, :settings, fn ->
      {~U[2028-02-29 12:00:00.000000Z], []}
    end)

    f = Fixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader"))
    {:ok, v, _} = live(signed_in(conn), "/companies/#{f.success.company_id}")
    refute has_element?(v, "#calculations button")
    assert has_element?(v, "#company-orders")
  end

  defp reference(v) do
    click(v, "Show reference")

    [ref] =
      render(v)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#calculations-copy")
      |> LazyHTML.attribute("value")

    ref
  end

  defp swap_session(v, conn) do
    Phoenix.LiveView.send_update(v.pid, CrmWeb.ExplanationPanel,
      id: "calculations",
      session: get_session(conn)
    )

    render(v)
  end

  defp send_update_check(v) do
    Phoenix.LiveView.send_update(v.pid, CrmWeb.ExplanationPanel,
      id: "calculations",
      recheck: true
    )

    render(v)
  end

  defp replay(v, ref), do: v |> form("#calculations-replay", reference: ref) |> render_submit()
  defp click(v, label), do: v |> element("#calculations button", label) |> render_click()

  defp activate(draft) do
    given("crm.save_metric_formula", draft)

    given("crm.activate_metric_formula", %{
      metric_id: draft.metric_id,
      version: 1,
      expected_revision: 2,
      confirmed: true,
      effective_date: "2026-12-01",
      review_digest: Crm.Metrics.Package.digest(draft.formula_json)
    })

    given("crm.set_metric_enabled", %{
      metric_id: draft.metric_id,
      expected_revision: 3,
      enabled: true
    })
  end
end

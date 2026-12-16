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
    CrmWeb.ExplanationExamples.activate(draft)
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
    {id, metric, set} = CrmWeb.ExplanationExamples.opportunity()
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
    {:ok, list, _} = live(signed, "/opportunities")
    list |> element("#preview-#{id}") |> render_click()
    list |> element("#opportunity-preview button", "Explain") |> render_click()
    assert has_element?(list, "#opportunity-preview-result", "0.5 ratio")
    refute has_element?(list, "#opportunity-preview-replay")
    list |> element("#dismiss-preview") |> render_click()
    refute has_element?(list, "#opportunity-preview")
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

  test "the first explanation after a currency change uses fresh data and closes on grouping", %{
    conn: conn
  } do
    f = Fixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader"))
    metric = f.expected["metric_id"]
    company = f.success.company_id

    json =
      ~s|{"columns":["name","owner","metric:#{metric}"],"dir":"asc","filter":null,"sort":"name","version":1}|

    given("crm.publish_workspace_view", %{kind: "company", definition: json})
    v = shared(signed_in(conn, "reader", without(["crm.company_abv_totals"])))
    selector = "#explain-#{company}-#{metric}"

    given("crm.set_reporting_currency", %{
      reporting_id: "organization",
      expected_revision: 1,
      currency_code: "EUR"
    })

    v |> element(selector) |> render_click()
    assert has_element?(v, "#table-calculations-result", "EUR")
    refute has_element?(v, "#company-preview")
    v |> form("#company-group", dimension: "owner") |> render_change()
    assert has_element?(v, "#companies th", "Account owner")
    refute has_element?(v, "#table-calculations-result")

    v |> element(selector) |> render_click()
    assert has_element?(v, "#table-calculations-result", "reporting currency EUR")

    given("crm.set_reporting_currency", %{
      reporting_id: "organization",
      expected_revision: 2,
      currency_code: "PLN"
    })

    v |> element("#select-#{company}") |> render_click()
    refute has_element?(v, "#table-calculations-result")
  end

  test "table and linked preview keep distinct references and lose a replaced column", %{
    conn: conn
  } do
    f = Fixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader"))
    metric = f.expected["metric_id"]
    company = f.success.company_id
    view = publish(metric)
    v = shared(signed_in(conn))
    selector = "#explain-#{company}-#{metric}"
    v |> element(selector) |> render_click()
    assert has_element?(v, "#table-calculations-result", "80000 PLN")
    refute has_element?(v, "#company-preview")
    v |> element("#table-calculations button", "Show reference") |> render_click()

    [ref] =
      render(v)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#table-calculations-copy")
      |> LazyHTML.attribute("value")

    v |> element("#company-#{company} a") |> render_click()
    refute has_element?(v, "#table-calculations-result")
    v |> element("#company-preview button", "Explain") |> render_click()
    assert has_element?(v, "#preview-#{metric}-result", "80000 PLN")
    v |> form("#preview-#{metric}-replay", reference: ref) |> render_submit()
    refute has_element?(v, "#preview-#{metric}-result")
    v |> element("#company-preview button", "Current result") |> render_click()
    assert has_element?(v, "#preview-#{metric}-result")
    limited = shared(signed_in(conn, "reader", without(["crm.explain_company_abv"])))
    assert has_element?(limited, "td", "PLN")
    refute has_element?(limited, selector)

    assert [%{total_micros: 80_000_000_000} | _] =
             :sys.get_state(limited.pid).socket.assigns.abv_totals

    given("crm.revise_workspace_view", %{
      workspace_view_id: view,
      expected_revision: 1,
      definition: ~s|{"columns":["name"],"dir":"asc","filter":null,"sort":"name","version":1}|
    })

    v |> element("#company-preview button", "Current result") |> render_click()
    refute has_element?(v, "#preview-#{metric}-result")
    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    refute has_element?(v, selector)
    reopened = shared(signed_in(conn))
    reopened |> element("#company-#{company} a") |> render_click()
    refute has_element?(reopened, "#company-preview button", "Explain")
  end

  test "a formula explanation belongs only to a displayed record and column", %{conn: conn} do
    draft = Fixtures.requests("save_metric_formula", nil).success
    CrmWeb.ExplanationExamples.activate(draft)
    company = given("crm.add_company", %{}, :company_id)
    publish(draft.metric_id)
    v = shared(signed_in(conn))
    v |> element("#explain-#{company}-#{draft.metric_id}") |> render_click()
    assert has_element?(v, "#table-calculations-result", "Unknown")
    v |> render_click("explain", %{"record" => "other", "metric" => draft.metric_id})
    refute has_element?(v, "#table-calculations-result")
  end

  test "only the author can explicitly replace a view after the metric is disabled", %{conn: conn} do
    f = Fixtures.requests("find_company_abv", CrmWeb.ApiCase.member("reader"))
    metric = f.expected["metric_id"]
    publish(metric)
    v = shared(signed_in(conn, "reader"))
    v |> element("#explain-#{f.success.company_id}-#{metric}") |> render_click()
    assert has_element?(v, "#table-calculations-result")
    given("crm.set_metric_enabled", %{metric_id: metric, expected_revision: 3, enabled: false})
    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    refute has_element?(v, "#table-calculations")
    v |> element("#workspace-menu") |> render_click()
    refute has_element?(v, "[phx-click='workspace:revise']")
    {:ok, author, _} = live(signed_in(conn), "/companies")
    author |> element("#workspace-menu") |> render_click()
    refute has_element?(author, "[phx-click='workspace:open']")
    author |> element("[phx-click='workspace:revise']") |> render_click()
    assert has_element?(author, "#workspace-review", "may show more")
    author |> form("#workspace-review") |> render_submit()
    assert has_element?(author, "#workspace-current", "revision 2")
    reader = shared(signed_in(conn, "reader"))
    refute has_element?(reader, "[phx-click='explain']")
    assert has_element?(reader, "#company-#{f.success.company_id}")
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

  defp publish(metric) do
    json =
      ~s|{"columns":["name","metric:#{metric}"],"dir":"asc","filter":null,"sort":"name","version":1}|

    given("crm.publish_workspace_view", %{kind: "company", definition: json}, :workspace_view_id)
  end

  defp shared(conn) do
    {:ok, v, _} = live(conn, "/companies")
    v |> element("#workspace-menu") |> render_click()
    v |> element("[phx-click='workspace:open']") |> render_click()
    v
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
end

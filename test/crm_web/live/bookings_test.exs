defmodule CrmWeb.BookingsLiveTest do
  use CrmWeb.LiveCase

  test "enter, replace and withdraw a sourced project on the company", %{conn: conn} do
    company = given("crm.add_company", %{}, :company_id)

    opportunity =
      given(
        "crm.create_opportunity",
        %{name: "Order review", company_id: company},
        :opportunity_id
      )

    {:ok, v, _} = live(signed_in(conn), "/companies/#{company}")

    for months <- [4, 5] do
      v |> form("#order-lookup", booking_id: "order-1") |> render_submit()

      v
      |> form("#order-review",
        opportunity_id: opportunity,
        effective_date: "2025-11-01",
        lines: %{
          "0" => %{
            line_id: "p1",
            starts_on: "2026-11-01",
            rate: "20 000,000001",
            currency_code: "EUR",
            months: to_string(months)
          }
        }
      )
      |> render_submit()

      v |> form("#order-accept", confirmed: "yes") |> render_submit()
      assert render(element(v, "#company-orders")) =~ "Saved."
    end

    assert v |> form("#order-lookup", booking_id: "order-1") |> render_submit() =~ "Revision 2"

    assert v |> form("#order-withdraw", confirmed: "yes", reason: "cancelled") |> render_submit() =~
             "Saved."
  end

  test "line errors preserve the other rows, localized rate and position options through preview",
       %{conn: conn} do
    company = given("crm.add_company", %{}, :company_id)

    opportunity =
      given("crm.create_opportunity", %{name: "Linked", company_id: company}, :opportunity_id)

    {:ok, v, _} = live(signed_in(conn), "/companies/#{company}")
    v |> form("#order-lookup", booking_id: "mixed") |> render_submit()
    refute has_element?(v, "#order-review textarea")
    refute has_element?(v, "#order-0-basis")
    refute has_element?(v, "#order-0-term")

    project = %{
      line_id: "p1",
      starts_on: "2026-03-01",
      months: "4",
      rate: "20 000,123456",
      currency_code: "PLN"
    }

    v
    |> form("#order-review",
      opportunity_id: opportunity,
      effective_date: "2025-11-01",
      lines: %{"0" => project}
    )
    |> render_change()

    v |> element("[phx-click='add-line']") |> render_click()
    v |> form("#order-review", lines: %{"1" => %{kind: "ta_position"}}) |> render_change()

    v
    |> form("#order-review", lines: %{"1" => %{term: "indefinite", basis: "daily"}})
    |> render_change()

    refute has_element?(v, "#order-1-months")

    v
    |> form("#order-review",
      lines: %{
        "1" => %{line_id: "p1", starts_on: "2026-04-02", rate: "1,000.12", currency_code: "EUR"}
      }
    )
    |> render_submit()

    assert has_element?(v, "#order-1-rate-error", "six decimals")
    assert has_element?(v, "#order-1-line_id-error", "different ID")
    assert has_element?(v, "#order-0-rate[value='20 000,123456']")
    assert has_element?(v, "#order-1-rate[value='1,000.12']")
    refute has_element?(v, "#order-accept")

    v
    |> form("#order-review", lines: %{"1" => %{line_id: "p2", rate: "900.50"}})
    |> render_submit()

    assert has_element?(v, "#order-accept", "20000.123456")
    assert has_element?(v, "#order-accept", "annual plan revision 0")
    v |> element("[phx-click='back']") |> render_click()
    assert has_element?(v, "#order-1-basis option[selected][value='daily']")
    assert has_element?(v, "#order-1-term option[selected][value='indefinite']")
    v |> element("#order-line-1 [phx-click='remove-line']") |> render_click()
    refute has_element?(v, "#order-line-1")
    v |> form("#order-review") |> render_submit()
    v |> form("#order-accept", confirmed: "yes") |> render_submit()
    assert has_element?(v, "#company-orders", "Saved.")
    v |> form("#order-lookup", booking_id: "mixed") |> render_submit()
    assert has_element?(v, "#order-0-rate[value='20000.123456']")
    refute has_element?(v, "#order-line-1")
  end

  test "losing the session clears an open order on the next edit", %{conn: conn} do
    company = given("crm.add_company", %{}, :company_id)
    signed = signed_in(conn)
    {:ok, v, _} = live(signed, "/companies/#{company}")
    v |> form("#order-lookup", booking_id: "revoked-order") |> render_submit()

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    v |> element("[phx-click='add-line']") |> render_click()
    refute has_element?(v, "#order-review")
    refute has_element?(v, "#order-lookup")
    refute render(v) =~ "revoked-order"
  end

  test "review the year before setting days", %{conn: conn} do
    {:ok, v, _} = live(signed_in(conn), "/settings/accounts?section=metrics")
    v |> form("#plan-year", year: "2026") |> render_submit()

    assert v
           |> form("#plan-save", confirmed: "yes", days: "227", source_code: "plan-2026")
           |> render_submit() =~ "Saved."

    assert v |> form("#plan-year", year: "2026") |> render_submit() =~ "227 days"
  end

  test "only the bound manual ABV column displays the total and disable clears it", %{conn: conn} do
    f = Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("seller"))
    id = f.expected["metric_id"]
    signed = signed_in(conn)
    {:ok, detail, _} = live(signed, "/companies/#{f.success.company_id}")
    assert has_element?(detail, "#company-orders", "PLN")
    {:ok, v, _} = live(signed, "/companies")

    for selector <- [
          "#workspace-menu",
          "[phx-click='workspace:field'][phx-value-id='metric:#{id}']",
          "#workspace-publish"
        ] do
      v |> element(selector) |> render_click()
    end

    v |> form("#workspace-review") |> render_submit()
    assert has_element?(v, "td", "PLN")
    given("crm.add_company", %{})
    v |> element("#workspace-menu") |> render_click()
    assert has_element?(v, "td", "PLN")

    given("crm.set_metric_enabled", %{metric_id: id, expected_revision: 3, enabled: false})
    send(v.pid, :directory_access)
    refute has_element?(v, "td", "PLN")
    {:ok, reopened, _} = live(signed, "/companies/#{f.success.company_id}")
    refute has_element?(reopened, "#company-orders", "PLN")
  end

  test "ambiguous rates require a choice and exact fractions reopen safely", %{conn: conn} do
    {v, _, _} = open_order(conn)
    before = events()

    for {rate, grouped} <- [{"20,000", "20 000"}, {"1.500", "1 500"}, {"123,456", "123 456"}] do
      v |> form("#order-review", lines: %{"0" => %{rate: rate}}) |> render_submit()
      assert has_element?(v, "#order-0-rate-error", grouped)
      assert has_element?(v, "#order-0-rate-error", rate <> "0")
      refute has_element?(v, "#order-accept")
    end

    assert events() == before
    v |> form("#order-review", lines: %{"0" => %{rate: "1.2340"}}) |> render_submit()
    save(v)
    lookup(v)
    assert has_element?(v, "#order-0-rate[value='1.2340']")
    v |> form("#order-review") |> render_submit()
    assert has_element?(v, "#order-accept", "1.2340 EUR")
  end

  test "a qualification change keeps both lines until fresh review", %{conn: conn} do
    {v, company, _} = open_order(conn)
    add_project(v)
    v |> form("#order-review") |> render_submit()

    given("crm.set_company_icp", %{
      company_id: company,
      icp: false,
      expected_revision: 0,
      expected_lifecycle_revision: 0
    })

    before = events()
    v |> form("#order-accept", confirmed: "yes") |> render_submit()
    recover(v)
    assert events() == before
    v |> form("#order-review") |> render_submit()
    save(v)
    assert events() == before + 1
  end

  test "a company rename keeps both lines until fresh review", %{conn: conn} do
    {v, company, _} = open_order(conn)
    add_project(v)
    v |> form("#order-review") |> render_submit()
    given("crm.edit_company", %{company_id: company, name: "Renamed"})
    before = events()
    v |> form("#order-accept", confirmed: "yes") |> render_submit()
    recover(v)
    assert events() == before
    v |> form("#order-review") |> render_submit()
    save(v)
    assert events() == before + 1
  end

  test "a concurrent correction and rename require comparison with current terms", %{conn: conn} do
    {v, company, signed} = open_order(conn)
    v |> form("#order-review") |> render_submit()
    save(v)
    lookup(v)
    add_project(v)
    v |> form("#order-review", reason: "attribution") |> render_submit()
    {:ok, other, _} = live(signed, "/companies/#{company}")
    lookup(other)
    other |> form("#order-review", lines: %{"0" => %{rate: "777"}}) |> render_submit()
    save(other)
    given("crm.edit_company", %{company_id: company, name: "Updated"})
    before = events()
    Phoenix.LiveView.send_update(v.pid, CrmWeb.BookingPanel, id: "company-orders", recheck: true)
    recover(v)
    assert has_element?(v, "#company-orders", "Revision 2")
    assert has_element?(v, "#company-orders", "777 EUR")
    assert has_element?(v, "#order-review option[selected][value='attribution']")
    assert events() == before
    v |> form("#order-review") |> render_submit()
    save(v)
    lookup(v)
    assert has_element?(v, "#company-orders", "Revision 3")
  end

  test "a stale draft disappears on sign out before refresh", %{conn: conn} do
    {v, company, signed} = open_order(conn)
    v |> form("#order-review") |> render_submit()
    given("crm.edit_company", %{company_id: company, name: "Updated"})
    v |> form("#order-accept", confirmed: "yes") |> render_submit()
    before = events()

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    v |> element("#order-refresh") |> render_click()
    refute has_element?(v, "#order-review")
    refute render(v) =~ "draft-project"
    assert events() == before
  end

  test "an edit arriving with a source change survives refresh until the source disappears", %{
    conn: conn
  } do
    {v, company, _} = open_order(conn)
    v |> form("#order-review") |> render_submit()
    save(v)
    lookup(v)
    given("crm.edit_company", %{company_id: company, name: "Changed"})

    v
    |> form("#order-review", reason: "benchmark", lines: %{"0" => %{rate: "8,765432"}})
    |> render_submit()

    refute has_element?(v, "#order-accept")
    v |> element("#order-refresh") |> render_click()
    assert has_element?(v, "#order-0-rate[value='8,765432']")
    assert has_element?(v, "#order-review option[selected][value='benchmark']")
    given("crm.delete_company", %{company_id: company})
    before = events()
    v |> form("#order-review") |> render_submit()
    refute has_element?(v, "#order-review")
    refute render(v) =~ "draft-project"
    assert events() == before
  end

  test "a server refusal for a changed plan keeps the correction and forces new pins", %{
    conn: conn
  } do
    {v, _, _} = open_order(conn)
    v |> form("#order-review") |> render_submit()
    save(v)
    lookup(v)
    add_project(v)
    v |> form("#order-review", lines: %{"1" => %{kind: "ta_position"}}) |> render_change()

    v
    |> form("#order-review",
      reason: "benchmark",
      lines: %{"1" => %{basis: "daily", term: "indefinite"}}
    )
    |> render_submit()

    assert has_element?(v, "#order-accept", "annual plan revision 0")

    given("crm.set_booking_day_benchmark", %{
      benchmark_id: "2026",
      expected_revision: 0,
      annual_days: 227,
      source_code: "plan-2026",
      confirmed: true
    })

    before = events()
    v |> form("#order-accept", confirmed: "yes") |> render_submit()
    recover(v)
    assert has_element?(v, "#order-review option[selected][value='benchmark']")
    assert has_element?(v, "#order-1-term option[selected][value='indefinite']")
    v |> form("#order-review") |> render_submit()
    assert has_element?(v, "#order-accept", "annual plan revision 1")
    assert events() == before
    save(v)
    assert events() == before + 1
  end

  defp open_order(conn) do
    company = given("crm.add_company", %{}, :company_id)

    opportunity =
      given("crm.create_opportunity", %{name: "Linked", company_id: company}, :opportunity_id)

    signed = signed_in(conn)
    {:ok, v, _} = live(signed, "/companies/#{company}")
    lookup(v)

    v
    |> form("#order-review",
      opportunity_id: opportunity,
      effective_date: "2025-11-01",
      lines: %{"0" => project("draft-project", "20 000,123456")}
    )
    |> render_change()

    {v, company, signed}
  end

  defp lookup(v), do: v |> form("#order-lookup", booking_id: "draft-order") |> render_submit()

  defp project(id, rate),
    do: %{line_id: id, starts_on: "2026-03-01", months: "4", rate: rate, currency_code: "EUR"}

  defp add_project(v) do
    v |> element("[phx-click='add-line']") |> render_click()
    v |> form("#order-review", lines: %{"1" => project("second", "45,50")}) |> render_change()
  end

  defp recover(v) do
    refute has_element?(v, "#order-accept")
    assert has_element?(v, "#order-refresh")
    v |> element("#order-refresh") |> render_click()
    refute has_element?(v, "#order-accept")
    assert has_element?(v, "#order-0-line_id[value='draft-project']")
    assert has_element?(v, "#order-1-rate[value='45,50']")
  end

  defp save(v) do
    v |> form("#order-accept", confirmed: "yes") |> render_submit()
    assert has_element?(v, "#company-orders", "Saved.")
  end

  defp events, do: Crm.Repo.aggregate(EhosContract.Event, :count)
end

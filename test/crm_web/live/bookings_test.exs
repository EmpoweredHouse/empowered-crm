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
end

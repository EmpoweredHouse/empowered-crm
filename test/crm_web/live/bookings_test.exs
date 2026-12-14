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
        lines_json: "p1 fixed_project 2026-11-01 monthly 20000 EUR #{months}"
      )
      |> render_submit()

      v |> form("#order-accept", confirmed: "yes") |> render_submit()
      assert render(element(v, "#company-orders")) =~ "Saved."
    end

    assert v |> form("#order-lookup", booking_id: "order-1") |> render_submit() =~ "Revision 2"

    assert v |> form("#order-withdraw", confirmed: "yes", reason: "cancelled") |> render_submit() =~
             "Saved."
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
    given("crm.set_metric_enabled", %{metric_id: id, expected_revision: 3, enabled: false})
    send(v.pid, :directory_access)
    refute has_element?(v, "td", "PLN")
    {:ok, reopened, _} = live(signed, "/companies/#{f.success.company_id}")
    refute has_element?(reopened, "#company-orders", "PLN")
  end
end

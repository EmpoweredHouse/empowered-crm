defmodule CrmWeb.DashboardsLiveTest do
  use CrmWeb.LiveCase

  test "a member builds a dashboard of opportunities by stage", %{conn: conn} do
    given("crm.create_opportunity", %{name: "A", stage: "meeting"})
    given("crm.create_opportunity", %{name: "B", stage: "meeting"})
    given("crm.create_opportunity", %{name: "C", stage: "customer"})

    {:ok, view, _html} = live(signed_in(conn), ~p"/dashboards")

    {:ok, view, _html} =
      view |> element("#add-dashboard") |> render_click() |> follow_redirect(signed_in(conn))

    view
    |> form("#widget-form", widget: %{query: "crm.list_opportunities"})
    |> render_change()

    view
    |> form("#widget-form",
      widget: %{
        title: "By stage",
        kind: "bar",
        query: "crm.list_opportunities",
        group_by: "stage"
      }
    )
    |> render_submit()

    view
    |> form("#widget-form",
      widget: %{
        title: "Won",
        kind: "number",
        query: "crm.list_opportunities",
        parameters: ~s({"stage": "customer"})
      }
    )
    |> render_submit()

    view |> form("#dashboard-form", dashboard: %{title: "Pipeline"}) |> render_submit()

    assert view |> element("#record-title") |> render() =~ "Pipeline"
    assert view |> element("#widget-0-bars") |> render() =~ "Meeting"
    assert view |> element("#widget-1-total") |> render() =~ "1"
    refute has_element?(view, "#dashboard-editor")
  end

  test "a widget shows nothing of a list the viewer may not read", %{conn: conn} do
    id =
      given(
        "crm.create_dashboard",
        %{
          title: "Pipeline",
          layout: %{widgets: [%{title: "All", kind: "number", query: "crm.list_opportunities"}]}
        },
        :dashboard_id
      )

    conn = signed_in(conn, "member-ann", without(["crm.list_opportunities"]))
    {:ok, view, _html} = live(conn, ~p"/dashboards/#{id}")

    assert has_element?(view, "#widget-0-refused")
    refute has_element?(view, "#widget-0-total")
  end

  test "a member stars a dashboard, and it shows in their favorites alone", %{conn: conn} do
    id = given("crm.create_dashboard", %{title: "Pipeline"}, :dashboard_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/dashboards/#{id}")

    view |> element("#favorite") |> render_click()
    assert view |> element("#favorites") |> render() =~ "Pipeline"

    {:ok, other, _html} = live(signed_in(conn, "member-ann"), ~p"/dashboards/#{id}")
    refute has_element?(other, "#favorites")

    view |> element("#favorite") |> render_click()
    refute has_element?(view, "#favorites")
  end

  test "a favorite of a kind of record there is not is ignored", %{conn: conn} do
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    render_hook(view, "favorite", %{"kind" => "invoice", "id" => "x"})
    assert render(view) =~ "Companies"
    refute has_element?(view, "#favorites")
  end

  test "a favorite record no longer there leaves the sidebar", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    Crm.Favorites.add("member-tim", "company", id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    assert view |> element("#favorites") |> render() =~ "Airbnb"

    given("crm.delete_company", %{company_id: id})
    given("crm.destroy_company", %{company_id: id})
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    refute has_element?(view, "#favorites")
  end

  test "the sidebar's favorites show at every width, and its name leads home", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    Crm.Favorites.add("member-tim", "company", id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")

    assert has_element?(view, "#favorites:not(.hidden) a:not(.hidden)", "Airbnb")
    assert has_element?(view, ~s(#crm-nav a#home[href="/"]))
  end
end

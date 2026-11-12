defmodule CrmWeb.CampaignsLiveTest do
  use CrmWeb.LiveCase

  test "a member writes a campaign, gives it a list and schedules it", %{conn: conn} do
    brian =
      given(
        "crm.add_person",
        %{name: %{first_name: "Brian"}, emails: %{primary_email: "b@x.org"}},
        :person_id
      )

    list = given("crm.create_list", %{name: "Customers"}, :list_id)
    given("crm.add_to_list", %{list_id: list, person_id: brian})

    {:ok, view, _html} = live(signed_in(conn), ~p"/campaigns")
    assert view |> element("#list-#{list}") |> render() =~ "Brian"

    {:ok, view, _html} =
      view
      |> form("#campaign-form", %{"campaign" => %{"name" => "Launch"}})
      |> render_submit()
      |> follow_redirect(signed_in(conn))

    html = view |> element("#schedule-form") |> render_submit(%{send_at: "2026-11-01T09:00"})
    assert html =~ "A campaign is scheduled with a subject, a text and a list"

    view
    |> form("#campaign-form", campaign: %{subject: "We launched", list_id: list, body: "Hello"})
    |> render_submit()

    view |> element("#schedule-form") |> render_submit(%{send_at: "2026-11-01T09:00"})
    assert view |> element("#campaign-status") |> render() =~ "Scheduled"
  end

  test "a member who may not write campaigns sees no form", %{conn: conn} do
    {:ok, view, _html} =
      live(signed_in(conn, "member-ann", without(["crm.create_campaign"])), ~p"/campaigns")

    refute has_element?(view, "#campaign-form")
  end

  test "a campaign's page and a company's each have one heading of the first level", %{
    conn: conn
  } do
    campaign = given("crm.create_campaign", %{name: "Launch"}, :campaign_id)
    {:ok, _view, html} = live(signed_in(conn), ~p"/campaigns/#{campaign}")
    assert [h1] = html |> LazyHTML.from_fragment() |> LazyHTML.query("h1") |> Enum.to_list()
    assert LazyHTML.text(h1) =~ "Launch"

    company = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, _view, html} = live(signed_in(conn), ~p"/companies/#{company}")
    assert [h1] = html |> LazyHTML.from_fragment() |> LazyHTML.query("h1") |> Enum.to_list()
    assert LazyHTML.text(h1) =~ "Airbnb"
  end
end

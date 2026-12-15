defmodule CrmWeb.PeopleLiveTest do
  use CrmWeb.LiveCase

  test "duplicate names navigate by identity within the applied search", %{conn: conn} do
    member = signed_in(conn)

    [first, second] =
      Enum.sort(
        for _ <- 1..2, do: given("crm.add_person", %{name: %{first_name: "Twin"}}, :person_id)
      )

    given("crm.add_person", %{name: %{first_name: "Other"}}, :person_id)
    {:ok, view, _} = live(member, "/people")
    view |> form("#people-toolbar-search", q: "Twin") |> render_change()
    render_patch(view, assert_patch(view) <> "&preview=#{first}")
    assert has_element?(view, "#directory-next")
    refute has_element?(view, "#directory-previous")
    view |> element("#directory-next") |> render_click()
    assert has_element?(view, ~s(#preview-open[href^="/people/#{second}?"]))

    {:ok, detail, _} =
      view |> element("#preview-open") |> render_click() |> follow_redirect(member)

    assert has_element?(detail, ~s(#directory-previous[href^="/people/#{first}?"]))
    refute has_element?(detail, "#directory-next")
  end

  test "reload keeps private controls in the original session only", %{conn: conn} do
    member = signed_in(conn)
    {:ok, view, _} = live(member, "/people")
    view |> form("#people-toolbar-search", q: "private-marker") |> render_change()
    path = assert_patch(view)
    assert path =~ ~r|^/people\?view=[A-Za-z0-9_-]{43}$|
    {:ok, same, _} = live(member, path)
    assert has_element?(same, "#people-toolbar-search input[value=private-marker]")

    for other <- [signed_in(conn), signed_in(conn, "someone-else"), member] do
      target = if other == member, do: path <> "&view=invalid", else: path
      {:ok, denied, _} = live(other, target)
      assert has_element?(denied, "#directory-paused")
      refute render(denied) =~ "private-marker"
      denied |> element("#directory-reset") |> render_click()
      assert_patch(denied, "/people")
    end
  end

  test "a member adds a person at a company and lands on their page", %{conn: conn} do
    company = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/people")

    view |> element("#add-person") |> render_click()

    {:ok, view, _html} =
      view
      |> form("#person-form",
        person: %{
          first_name: "Brian",
          last_name: "Chesky",
          email: "brian@airbnb.com",
          company_id: company
        }
      )
      |> render_submit()
      |> follow_redirect(signed_in(conn))

    assert view |> element("#record-title") |> render() =~ "Brian Chesky"
    assert view |> element("#person-company") |> render() =~ "Airbnb"
  end

  test "the table filters by company", %{conn: conn} do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)

    brian =
      given("crm.add_person", %{name: %{first_name: "Brian"}, company_id: airbnb}, :person_id)

    patrick = given("crm.add_person", %{name: %{first_name: "Patrick"}}, :person_id)

    {:ok, view, _html} = live(signed_in(conn), ~p"/people")
    assert has_element?(view, "#person-#{patrick}")

    view |> form("#people-filter", %{company: airbnb}) |> render_change()
    assert has_element?(view, "#person-#{brian}")
    refute has_element?(view, "#person-#{patrick}")
  end

  test "a row opens the person in a panel, which opens their page", %{conn: conn} do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)

    brian =
      given(
        "crm.add_person",
        %{
          name: %{first_name: "Brian"},
          emails: %{primary_email: "brian@airbnb.com"},
          company_id: airbnb
        },
        :person_id
      )

    {:ok, view, _html} = live(signed_in(conn), ~p"/people")
    refute has_element?(view, "#person-preview")

    view |> element("#person-#{brian} > td:first-child") |> render_click()
    assert_patch(view, ~p"/people?preview=#{brian}")
    assert view |> element("#person-preview") |> render() =~ "brian@airbnb.com"
    assert view |> element("#person-preview") |> render() =~ "Airbnb"
    assert has_element?(view, ~s(#preview-open[href^="/people/#{brian}?"]))

    view |> element("#preview-close") |> render_click()
    refute has_element?(view, "#person-preview")
  end

  test "the panel shows a person a filter hides, and the list's links leave it out", %{
    conn: conn
  } do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    given("crm.add_person", %{name: %{first_name: "Brian"}, company_id: airbnb}, :person_id)

    patrick =
      given(
        "crm.add_person",
        %{name: %{first_name: "Patrick"}, emails: %{primary_email: "p@stripe.com"}},
        :person_id
      )

    {:ok, view, _html} = live(signed_in(conn), ~p"/people")
    view |> form("#people-filter", company: airbnb) |> render_change()
    render_patch(view, assert_patch(view) <> "&preview=#{patrick}")

    refute has_element?(view, "#person-#{patrick}")
    assert view |> element("#person-preview") |> render() =~ "p@stripe.com"

    refute view |> element("#people-toolbar-trash") |> render() =~ "preview"
    refute view |> element("#sort-name") |> render() =~ "preview"
  end

  test "a second person is refused the primary email of the first", %{conn: conn} do
    given("crm.add_person", %{emails: %{primary_email: "brian@airbnb.com"}})
    {:ok, view, _html} = live(signed_in(conn), ~p"/people")
    view |> element("#add-person") |> render_click()

    html =
      view
      |> form("#person-form", person: %{first_name: "B", email: "BRIAN@airbnb.com"})
      |> render_submit()

    assert html =~ "Two people never share a primary email"
  end

  test "a person's page moves them to a company, and deletes them", %{conn: conn} do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    id = given("crm.add_person", %{name: %{first_name: "Brian"}}, :person_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/people/#{id}")

    view |> form("#move-person", %{company_id: airbnb}) |> render_change()
    assert view |> element("#person-company") |> render() =~ "Airbnb"

    view |> element("#delete-person") |> render_click()
    assert has_element?(view, "#record-in-trash")
    refute has_element?(view, "#move-person")
  end

  test "a person without the capability cannot move them", %{conn: conn} do
    id = given("crm.add_person", %{name: %{first_name: "Brian"}}, :person_id)

    conn =
      signed_in(conn, "member-ann", without(["crm.move_person_to_company", "crm.delete_person"]))

    {:ok, view, _html} = live(conn, ~p"/people/#{id}")

    refute has_element?(view, "#move-person")
    refute has_element?(view, "#delete-person")
  end

  test "the panel names a person's company even when it is in the trash", %{conn: conn} do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)

    brian =
      given("crm.add_person", %{name: %{first_name: "Brian"}, company_id: airbnb}, :person_id)

    given("crm.delete_company", %{company_id: airbnb})

    {:ok, view, _html} = live(signed_in(conn), ~p"/people?preview=#{brian}")
    assert view |> element("#person-preview") |> render() =~ "Airbnb"
  end

  test "a preview of an id that names nobody shows the list without a panel", %{conn: conn} do
    given("crm.add_person", %{name: %{first_name: "Brian"}}, :person_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/people?preview=nobody")
    assert has_element?(view, "#people")
    refute has_element?(view, "#person-preview")
  end
end

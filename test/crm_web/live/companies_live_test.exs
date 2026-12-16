defmodule CrmWeb.CompaniesLiveTest do
  use CrmWeb.LiveCase

  test "reload keeps private controls in the original session only", %{conn: conn} do
    member = signed_in(conn)
    {:ok, view, _} = live(member, "/companies")
    view |> form("#companies-toolbar-search", q: "private-marker") |> render_change()
    path = assert_patch(view)
    assert path =~ ~r|^/companies\?view=[A-Za-z0-9_-]{43}$|
    {:ok, same, _} = live(member, path)
    assert has_element?(same, "#companies-toolbar-search input[value=private-marker]")

    for other <- [signed_in(conn), signed_in(conn, "someone-else"), member] do
      target = if other == member, do: path <> "&view=invalid", else: path
      {:ok, denied, _} = live(other, target)
      assert has_element?(denied, "#directory-paused")
      refute render(denied) =~ "private-marker"
      denied |> element("#directory-reset") |> render_click()
      assert_patch(denied, "/companies")
    end
  end

  test "a visitor is sent to sign in through EHOS", %{conn: conn} do
    conn = conn |> put_req_header("accept", "text/html") |> get(~p"/companies")
    assert redirected_to(conn, 302) =~ "/auth/ehos/sign-in"
  end

  test "a member adds a company and lands on its page", %{conn: conn} do
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")

    view |> element("#add-company") |> render_click()

    {:ok, view, _html} =
      view
      |> form("#company-form", company: %{name: "Airbnb", domain: "airbnb.com"})
      |> render_submit()
      |> follow_redirect(signed_in(conn))

    assert view |> element("#record-title") |> render() =~ "Airbnb"
    assert view |> element("#company-owner") |> render() =~ "member-tim"
  end

  test "the table searches, and lists the trash apart", %{conn: conn} do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    brex = given("crm.add_company", %{name: "Brex"}, :company_id)
    given("crm.delete_company", %{company_id: brex})

    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    assert has_element?(view, "#company-#{airbnb}")
    refute has_element?(view, "#company-#{brex}")

    view |> form("#companies-toolbar-search", %{q: "zzz"}) |> render_change()
    refute has_element?(view, "#company-#{airbnb}")

    {:ok, view, _html} = live(signed_in(conn), ~p"/companies?trash=true")
    assert has_element?(view, "#company-#{brex}")

    view |> element("#restore-#{brex}") |> render_click()
    refute has_element?(view, "#company-#{brex}")
  end

  test "a person without the capability sees no button to add", %{conn: conn} do
    {:ok, view, _html} =
      live(signed_in(conn, "member-ann", without(["crm.add_company"])), ~p"/companies")

    refute has_element?(view, "#add-company")
  end

  test "a refused command shows its rule", %{conn: conn} do
    given("crm.add_company", %{name: "Airbnb", domain_name: %{primary_link_url: "airbnb.com"}})
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    view |> element("#add-company") |> render_click()

    html =
      view
      |> form("#company-form", company: %{name: "Airbnb again", domain: "https://www.airbnb.com"})
      |> render_submit()

    assert html =~ "Two companies never share a domain"
  end

  test "a company's page changes its details and deletes it to the trash", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies/#{id}")

    view |> element("#edit-company") |> render_click()
    view |> form("#company-form", company: %{name: "Airbnb, Inc."}) |> render_submit()
    assert view |> element("#record-title") |> render() =~ "Airbnb, Inc."

    view |> element("#delete-company") |> render_click()
    assert has_element?(view, "#record-in-trash")
    assert has_element?(view, "#restore-company")
  end

  test "a note written on a company's page is linked to it", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies/#{id}")

    view |> element("#tab-notes") |> render_click()
    view |> form("#add-note", note: %{title: "Kick-off", body: "Met Brian"}) |> render_submit()

    assert view |> element("#record-notes") |> render() =~ "Kick-off"
  end

  test "a company in the trash is deleted for good from there", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    given("crm.delete_company", %{company_id: id})

    {:ok, view, _html} = live(signed_in(conn), ~p"/companies?trash=true")
    view |> element("#destroy-#{id}") |> render_click()
    refute has_element?(view, "#company-#{id}")
    assert nil == CrmWeb.ContractCall.row(member(), "crm.find_company", %{company_id: id})
  end

  test "a member who may not destroy sees no button for it", %{conn: conn} do
    id = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    given("crm.delete_company", %{company_id: id})

    conn = signed_in(conn, "member-ann", without(["crm.destroy_company"]))
    {:ok, view, _html} = live(conn, ~p"/companies/#{id}")
    assert has_element?(view, "#restore-company")
    refute has_element?(view, "#destroy-company")
  end

  defp member, do: EhosContract.Actor.credential("member-tim", member_capabilities())

  test "a row opens the company in a panel, with its people and opportunities", %{conn: conn} do
    airbnb =
      given(
        "crm.add_company",
        %{name: "Airbnb", domain_name: %{primary_link_url: "airbnb.com"}},
        :company_id
      )

    given("crm.add_person", %{name: %{first_name: "Brian"}, company_id: airbnb}, :person_id)
    given("crm.create_opportunity", %{name: "Renewal", company_id: airbnb})

    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    refute has_element?(view, "#company-preview")

    view |> element("#company-#{airbnb} > td:nth-child(2)") |> render_click()
    assert_patch(view, ~p"/companies?preview=#{airbnb}")

    panel = view |> element("#company-preview") |> render()
    assert panel =~ "airbnb.com"
    assert panel =~ "Brian"
    assert panel =~ "Renewal"
    assert has_element?(view, ~s(#preview-open[href^="/companies/#{airbnb}?"]))
    refute view |> element("#companies-toolbar-trash") |> render() =~ "preview"

    view |> element("#preview-close") |> render_click()
    refute has_element?(view, "#company-preview")
  end

  test "the panel shows a company when the list is empty, and a trashed one as such", %{
    conn: conn
  } do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies")
    view |> form("#companies-toolbar-search", q: "zzz") |> render_change()
    render_patch(view, assert_patch(view) <> "&preview=#{airbnb}")
    assert has_element?(view, "#companies-empty")
    assert view |> element("#company-preview") |> render() =~ "Airbnb"
    refute has_element?(view, "#company-preview #preview-in-trash")

    given("crm.delete_company", %{company_id: airbnb})
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies?preview=#{airbnb}")
    assert has_element?(view, "#company-preview #preview-in-trash")
  end

  test "the panel leaves out what the person's roles do not let them read", %{conn: conn} do
    airbnb = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    conn = signed_in(conn, "member-ann", without(["crm.list_people"]))
    {:ok, view, _html} = live(conn, ~p"/companies?preview=#{airbnb}")

    panel = view |> element("#company-preview") |> render()
    refute panel =~ "Nobody works here yet"
    assert panel =~ "No opportunities yet"
  end

  test "a preview of an id that names no company shows the list without a panel", %{
    conn: conn
  } do
    given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/companies?preview=nothing")
    assert has_element?(view, "#companies")
    refute has_element?(view, "#company-preview")
  end
end

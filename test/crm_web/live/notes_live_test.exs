defmodule CrmWeb.NotesLiveTest do
  use CrmWeb.LiveCase

  test "a member writes a note, links it to a company and finds it there", %{conn: conn} do
    company = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    {:ok, view, _html} = live(signed_in(conn), ~p"/notes")

    {:ok, view, _html} =
      view |> element("#add-note") |> render_click() |> follow_redirect(signed_in(conn))

    view |> form("#note-form", note: %{title: "Kick-off", body: "Met Brian"}) |> render_submit()
    assert view |> element("#record-title") |> render() =~ "Kick-off"

    view |> form("#link-form", %{record: "company:#{company}"}) |> render_submit()
    assert has_element?(view, "#linked-company-#{company}")

    {:ok, view, _html} = live(signed_in(conn), ~p"/companies/#{company}")
    view |> element("#tab-notes") |> render_click()
    assert view |> element("#record-notes") |> render() =~ "Kick-off"
  end

  test "a note is not linked to a record twice", %{conn: conn} do
    company = given("crm.add_company", %{name: "Airbnb"}, :company_id)
    note = given("crm.create_note", %{title: "Kick-off"}, :note_id)
    given("crm.link_note", %{note_id: note, company_id: company})

    {:ok, view, _html} = live(signed_in(conn), ~p"/notes/#{note}")
    html = view |> form("#link-form", %{record: "company:#{company}"}) |> render_submit()
    assert html =~ "A note is linked to a record once"
  end

  test "a note deleted to the trash is listed there and restored", %{conn: conn} do
    note = given("crm.create_note", %{title: "Kick-off"}, :note_id)
    given("crm.delete_note", %{note_id: note})

    {:ok, view, _html} = live(signed_in(conn), ~p"/notes")
    refute has_element?(view, "#note-#{note}")

    {:ok, view, _html} = live(signed_in(conn), ~p"/notes?trash=true")
    view |> element("#restore-#{note}") |> render_click()
    refute has_element?(view, "#note-#{note}")
  end
end

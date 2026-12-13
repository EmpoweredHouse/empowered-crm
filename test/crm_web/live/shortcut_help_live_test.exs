defmodule CrmWeb.ShortcutHelpLiveTest do
  use CrmWeb.LiveCase

  test "keyboard and pointer share one named help dialog across workspace screens", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    conn = signed_in(conn)

    for path <- [
          ~p"/companies",
          ~p"/companies/#{id}",
          ~p"/opportunities/board",
          ~p"/settings/accounts"
        ] do
      {:ok, page, _} = live(conn, path)
      assert has_element?(page, ~s(#keybar[phx-hook="ShortcutHelp"]))

      assert has_element?(
               page,
               ~s(#help-open[aria-controls="shortcut-help"][aria-keyshortcuts="?"])
             )

      assert has_element?(
               page,
               ~s|dialog#shortcut-help[aria-labelledby="help-title"]:not([open])|
             )

      assert has_element?(page, "#shortcut-help #help-title", "Keyboard shortcuts")
      assert has_element?(page, "#shortcut-help #help-close[type=button]")
      assert has_element?(page, "#keybar > span [data-action]")
      assert has_element?(page, "#shortcut-help [data-action]")
    end
  end

  test "go-to shortcuts follow the member's list grants and either settings read", %{conn: conn} do
    for grant <- ["crm.connected_accounts_of_member", "crm.blocklist_of_member"] do
      reader =
        signed_in(conn, "reader", [
          grant,
          "crm.list_people",
          "crm.add_company",
          "crm.find_company"
        ])

      {:ok, page, _} = live(reader, ~p"/people")
      assert has_element?(page, "#shortcut-help #character-shortcuts[type=checkbox]")
      assert has_element?(page, "#nav-people[data-go-to=p]")
      assert has_element?(page, "#nav-settings[data-go-to=s]")
      refute has_element?(page, "[data-go-to=c]")
      assert has_element?(page, "#search-open")
    end

    {:ok, page, _} = live(signed_in(conn, "reader", []), ~p"/people")
    refute has_element?(page, "[data-go-to]")
    assert has_element?(page, "#help-open")
  end

  test "a filtered preview takes priority until it closes and trash drops creation", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    {:ok, page, _} = live(signed_in(conn), ~p"/companies")
    page |> form("#companies-toolbar-search", q: "North") |> render_change()
    path = assert_patch(page)
    render_patch(page, path <> "&preview=#{id}")
    assert hint_target(page) == "preview-open"

    page |> element("#preview-close") |> render_click()
    assert_patch(page, path)
    assert hint_target(page) == "add-company"

    page |> element("#add-company") |> render_click()
    assert hint_target(page) == "company-form-submit"
    page |> element("#company-form button", "Cancel") |> render_click()
    page |> element("#companies-toolbar-trash") |> render_click()
    assert hint_target(page) == nil
    assert has_element?(page, "#companies-toolbar-trash", "Back to the list")
  end

  test "the board, record and settings offer controls from their own page", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    conn = signed_in(conn)
    {:ok, board, _} = live(conn, ~p"/opportunities/board")
    assert hint_target(board) == "add-opportunity"
    {:ok, detail, _} = live(conn, ~p"/companies/#{id}")
    assert hint_target(detail) == "edit-company"
    detail |> element("#edit-company") |> render_click()
    assert hint_target(detail) == "company-form-submit"
    {:ok, settings, _} = live(conn, ~p"/settings/accounts")
    assert hint_target(settings) == "block-submit"
  end

  test "list, create and record access are independent", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)

    for {grants, path, target} <- [
          {["crm.list_companies"], ~p"/companies", nil},
          {["crm.list_opportunities"], ~p"/opportunities/board", "to-table"},
          {["crm.add_company"], ~p"/companies", "add-company"},
          {["crm.find_company"], ~p"/companies/#{id}", "favorite"},
          {["crm.blocklist_of_member"], ~p"/settings/accounts", nil},
          {["crm.connected_accounts_of_member"], ~p"/settings/accounts", nil},
          {[], ~p"/settings/accounts", nil},
          {[], ~p"/companies", nil}
        ] do
      {:ok, page, _} = live(signed_in(conn, "reader", grants), path)
      assert has_element?(page, "#help-open")
      assert hint_target(page) == target
    end
  end

  # Resolve the hook's priority list against the actual LiveView render.
  defp hint_target(page) do
    html = page |> render() |> LazyHTML.from_fragment()
    [targets] = html |> LazyHTML.query("#keybar") |> LazyHTML.attribute("data-targets")
    main = LazyHTML.query(html, "#workspace-page")

    Enum.find_value(Jason.decode!(targets), fn selector ->
      main |> LazyHTML.query(selector) |> LazyHTML.attribute("id") |> List.first()
    end)
  end
end

defmodule CrmWeb.DirectoryBoardTest do
  use CrmWeb.LiveCase

  for {path, kind} <- [{"/companies", :company}, {"/people", :person}] do
    test "#{path} keeps the same ordered membership through three pages", %{conn: conn} do
      expected = for i <- 101..151, do: add(unquote(kind), "Studio #{i}")
      {:ok, v, _} = live(signed_in(conn), unquote(path))
      v |> form("#directory-sort", sort: "name", dir: "desc") |> render_change()
      v |> form("form[id$='-toolbar-search']", q: "Studio") |> render_change()

      ids =
        for page <- 1..3, reduce: [] do
          acc ->
            if page > 1, do: v |> element("button", "Next") |> render_click()
            table = ids(v, "tbody tr")
            v |> element("#layout-board") |> render_click()
            assert has_element?(v, "#directory-board", "Page #{page}")
            assert has_element?(v, "#directory-ungrouped", "Ungrouped")
            assert ids(v, "#directory-board article") == table
            v |> element("#layout-table") |> render_click()
            assert ids(v, "tbody tr") == table
            [table | acc]
        end

      assert ids |> Enum.reverse() |> List.flatten() == Enum.reverse(expected)
      v |> element("#layout-board") |> render_click()

      for records <- Enum.drop(ids, 1) do
        v |> element("button", "Previous") |> render_click()
        assert ids(v, "#directory-board article") == records
      end
    end
  end

  test "active company identity separates duplicate names and inactive links are ungrouped", %{
    conn: conn
  } do
    for name <- ~w(Ada Ben Cy) do
      id = given("crm.add_company", %{name: "Twin"}, :company_id)
      given("crm.add_person", %{company_id: id, name: %{first_name: name}})
      if name == "Cy", do: given("crm.delete_company", %{company_id: id})
    end

    {:ok, v, _} = live(signed_in(conn), "/people")
    v |> element("#layout-board") |> render_click()
    assert length(ids(v, "#directory-board section")) == 3
    assert has_element?(v, "#directory-ungrouped", "Cy")
    refute has_element?(v, "#directory-ungrouped", "Ada")
  end

  test "a saved board pauses even when the company column was hidden", %{conn: conn} do
    add(:person, "Mira")
    {:ok, v, _} = live(signed_in(conn), "/people")
    v |> element("#directory-fields") |> render_click()
    v |> element("#column-company") |> render_click()
    v |> element("#layout-board") |> render_click()
    v |> element("#views-new") |> render_click()
    v |> form("#view-save", name: "Team") |> render_submit()
    {:ok, again, _} = live(signed_in(conn), "/people")
    assert has_element?(again, "#directory-board", "Mira")
    limited = signed_in(conn, "member-tim", without(["crm.page_companies"]))
    {:ok, p, html} = live(limited, "/people")
    refute html =~ "Mira"
    assert has_element?(p, "#view-repair", "table")
    p |> element("#view-confirm") |> render_click()
    assert has_element?(p, "#people", "Mira")
    refute has_element?(p, "#layout-board")
    render_click(p, "directory:layout", %{"layout" => "board", "grouping" => "company"})
    assert has_element?(p, "#directory-paused")
  end

  test "a denied label query clears the board until retry", %{conn: conn} do
    id = given("crm.add_company", %{name: "Sensitive"}, :company_id)
    given("crm.add_person", %{company_id: id, name: %{first_name: "Mira"}})
    {:ok, v, _} = live(signed_in(conn), "/people")
    v |> element("#layout-board") |> render_click()
    assert has_element?(v, "#directory-board", "Sensitive")

    Hammox.expect(CrmWeb.RecordQueryMock, :read, 2, fn
      actor, "crm.page_people", params ->
        CrmWeb.RecordQueryImpl.read(actor, "crm.page_people", params)

      _, "crm.page_companies", _ ->
        {:error, :outside_scope}
    end)

    v |> form("#people-toolbar-search", q: "Mira") |> render_change()
    assert has_element?(v, "#directory-paused")
    refute has_element?(v, "#directory-board")
    refute render(v) =~ "Sensitive"
    Hammox.stub_with(CrmWeb.RecordQueryMock, CrmWeb.RecordQueryImpl)
    v |> element("#directory-retry") |> render_click()
    assert has_element?(v, "#directory-board", "Sensitive")
  end

  test "unsupported grouping never substitutes another board", %{conn: conn} do
    for {path, field} <- [
          {"/companies", "company"},
          {"/people", "owner"},
          {"/people", "tags"},
          {"/companies", "revenue"}
        ] do
      {:ok, v, _} = live(signed_in(conn), path)
      refute has_element?(v, "[phx-value-grouping='#{field}']")
      render_click(v, "directory:layout", %{"layout" => "board", "grouping" => field})
      assert has_element?(v, "#directory-paused")
      refute has_element?(v, "#directory-board")
    end
  end

  test "owner buckets preserve order and a private board saves only its definition", %{conn: conn} do
    for {name, owner} <- [{"Aster", "Jordan"}, {"Bay", nil}, {"Cedar", "Jordan"}] do
      given("crm.add_company", %{name: name, account_owner_id: owner})
    end

    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies")
    [first, second, third] = ids(v, "#companies tr")
    v |> element("#layout-board") |> render_click()
    assert ids(v, "#directory-board article") == [first, third, second]
    assert has_element?(v, "#directory-ungrouped", "Bay")
    assert has_element?(v, "#directory-board h2", "Jordan")
    v |> form("#companies-toolbar-search", q: "Aster") |> render_change()
    refute has_element?(v, "#directory-board", "Bay")
    v |> element("#views-new") |> render_click()
    v |> form("#view-save", name: "Accounts") |> render_submit()
    {:ok, data} = Crm.DirectoryViews.read("member-tim", :company)
    definition = data.views[data.selected]["definition"]
    assert %{"version" => 2, "layout" => "board", "grouping" => "owner"} = definition
    refute inspect(definition) =~ "Jordan"
    refute inspect(definition) =~ "Aster"
    {:ok, again, _} = live(member, "/companies")
    assert has_element?(again, "#directory-board", "Bay")
    {:ok, other, _} = live(signed_in(conn, "other"), "/companies")
    refute has_element?(other, "#directory-board")
    assert has_element?(other, "#companies")
  end

  test "a trash board retains the existing preview and actions", %{conn: conn} do
    id = given("crm.add_company", %{name: "Return"}, :company_id)
    given("crm.delete_company", %{company_id: id})
    {:ok, v, _} = live(signed_in(conn), "/companies?trash=true")
    v |> element("#layout-board") |> render_click()
    v |> element("#directory-board article a") |> render_click()
    assert has_element?(v, "#company-preview", "Return")
    assert has_element?(v, "#destroy-#{id}")
    v |> element("#restore-#{id}") |> render_click()
    assert has_element?(v, "#directory-ungrouped", "No records")
    refute has_element?(v, "#directory-board article")
  end

  defp ids(view, selector),
    do:
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("id")

  defp add(:company, name), do: "company-" <> given("crm.add_company", %{name: name}, :company_id)

  defp add(:person, name),
    do: "person-" <> given("crm.add_person", %{name: %{first_name: name}}, :person_id)
end

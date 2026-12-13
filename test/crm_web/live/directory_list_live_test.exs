defmodule CrmWeb.DirectoryListLiveTest do
  use CrmWeb.LiveCase
  alias CrmWeb.{DirectoryControls, DirectorySnapshots, RecordQueryImpl, RecordQueryMock}
  alias EhosContract.Auth.{Session, Testing}

  test "page two, hidden columns and direction survive reload and Back", %{conn: conn} do
    for i <- 101..126, do: given("crm.add_company", %{name: "Shop #{i}"})
    member = signed_in(conn)
    {:ok, view, _} = live(member, "/companies")
    assert has_element?(view, "#companies", "Shop 101")
    refute has_element?(view, "#companies", "Shop 126")
    view |> element("button", "Next") |> render_click()
    second = assert_patch(view)
    view |> element("#directory-fields") |> render_click()
    view |> element("#column-domain") |> render_click()
    hidden = assert_patch(view)
    {:ok, list, _} = live(member, hidden)
    refute has_element?(list, "#sort-domain")
    assert has_element?(list, "#companies", "Shop 126")
    refute has_element?(list, "#companies", "Shop 101")
    list |> form("#directory-sort", sort: "name", dir: "desc") |> render_change()
    assert has_element?(list, "[role=status]", "Page 1")
    assert has_element?(list, "#companies tr:first-child", "Shop 126")
    render_patch(list, second)
    assert has_element?(list, "#sort-domain")
    assert has_element?(list, "[role=status]", "Page 2")
    list |> form("#companies-toolbar-search", q: "101") |> render_change()
    assert has_element?(list, "#companies", "Shop 101")
    assert has_element?(list, "[role=status]", "Page 1")
    list |> element("#directory-reset") |> render_click()
    assert has_element?(list, "#companies", "Shop 125")
  end

  test "a label outside the first picker page is resolved without listing companies", %{
    conn: conn
  } do
    for i <- 1..25, do: given("crm.add_company", %{name: "Company #{i}"})
    last = given("crm.add_company", %{name: "West"}, :company_id)
    given("crm.add_person", %{company_id: last, name: %{first_name: "Mara"}})
    given("crm.add_person", %{name: %{first_name: "Ben"}})
    {:ok, view, _} = live(signed_in(conn), "/people")
    assert has_element?(view, "#people", "West")
    refute has_element?(view, "#people-filter", "West")
    view |> element("#company-browse") |> render_click()
    view |> form("#directory-lookup", term: "West") |> render_change()
    view |> form("#people-filter", company: last) |> render_change()
    refute assert_patch(view) =~ last
    assert has_element?(view, "#people", "Mara")
    refute has_element?(view, "#people", "Ben")
    given("crm.delete_company", %{company_id: last})
    view |> element("#sort-name") |> render_click()
    assert has_element?(view, "#directory-paused")
    refute render(view) =~ "West"
    refute has_element?(view, "#people")
    given("crm.restore_company", %{company_id: last})
    view |> element("#directory-retry") |> render_click()
    assert has_element?(view, "#people", "Mara")
    refute has_element?(view, "#people", "Ben")
  end

  test "company access is checked before a stored sort or any company filter", %{conn: conn} do
    given("crm.add_person", %{name: %{first_name: "Mara"}})

    for grant <- ~w(crm.page_companies crm.list_companies crm.find_company) do
      member = signed_in(conn, "reader", without([grant]))
      session = get_session(member)
      opts = DirectoryControls.options(:person, true)
      original = DirectoryControls.default(:person, opts)

      for controls <- [
            %{original | sort: "company", columns: ["name"]},
            %{original | company: "private", columns: ["name"]},
            original
          ] do
        ref = DirectorySnapshots.put(session, "reader", controls)
        {:ok, view, _} = live(member, "/people?view=" <> ref)
        assert has_element?(view, "#directory-paused")
        refute render(view) =~ "Mara"
        view |> element("#directory-reset") |> render_click()
        assert has_element?(view, "#people", "Mara")

        refute has_element?(
                 view,
                 "#people-filter, #sort-company, #directory-sort option[value=company]"
               )
      end
    end
  end

  test "a revoked session removes rows, the preview and open controls", %{conn: conn} do
    id = given("crm.add_company", %{name: "Private row"}, :company_id)
    member = signed_in(conn)
    {:ok, view, _} = live(member, "/companies?preview=" <> id)
    view |> element("#directory-filter") |> render_click()
    assert has_element?(view, "#company-preview")
    Testing.sign_out(get_session(member, Session.session_key()))
    send(view.pid, :directory_access)
    refute render(view) =~ "Private row"
    refute has_element?(view, "#directory-editor, #companies, #company-preview, #add-company")
    view |> element("#directory-retry") |> render_click()
    assert has_element?(view, "#directory-paused")
  end

  test "a failed or malformed page never substitutes the previous result or all records", %{
    conn: conn
  } do
    given("crm.add_company", %{name: "Aster"})
    given("crm.add_company", %{name: "Dahlia"})
    {:ok, view, _} = live(signed_in(conn), "/companies")

    for result <- [{:error, :not_caught_up}, {:error, :outside_scope}, {:ok, [%{}]}] do
      Hammox.expect(RecordQueryMock, :read, fn _, "crm.page_companies", _ -> result end)
      view |> form("#companies-toolbar-search", q: "Aster") |> render_change()
      assert has_element?(view, "#directory-paused")
      refute render(view) =~ "Aster"
      refute has_element?(view, "#companies, #companies-empty")
      Hammox.stub_with(RecordQueryMock, RecordQueryImpl)
      view |> element("#directory-retry") |> render_click()
      assert has_element?(view, "#companies", "Aster")
      refute has_element?(view, "#companies", "Dahlia")
    end
  end

  test "literal, duplicate, foreign and obsolete URLs stay paused on retry", %{conn: conn} do
    member = signed_in(conn)
    given("crm.add_company", %{name: "Private row"})
    opts = DirectoryControls.options(:company, true)
    controls = DirectoryControls.default(:company, opts)

    ref =
      DirectorySnapshots.put(get_session(member), "member-tim", %{controls | sort: "obsolete"})

    for query <- [
          "view=" <> ref,
          "view=" <> String.duplicate("x", 43),
          "q=secret",
          "trash=true&trash=true",
          "trash=true&%74rash=true",
          "create=1&create=1",
          "filter[]=anything",
          "dir=broken",
          "view[bad]=1"
        ] do
      {:ok, view, _} = live(member, "/companies?" <> query)
      assert has_element?(view, "#directory-paused")
      view |> element("#directory-retry") |> render_click()
      refute render(view) =~ "Private row"
    end

    {:ok, view, _} = live(member, "/people?view=" <> ref)
    assert has_element?(view, "#directory-paused")
  end

  test "an oversized search keeps the applied results until corrected", %{conn: conn} do
    given("crm.add_company", %{name: "West"})
    given("crm.add_company", %{name: "East"})
    {:ok, view, _} = live(signed_in(conn), "/companies")
    search = "#companies-toolbar-search"
    view |> form(search, q: "West") |> render_change()
    view |> form(search, q: String.duplicate("ż", 65)) |> render_change()
    assert has_element?(view, search <> " [role=alert]", "128 bytes")
    assert has_element?(view, "#companies", "West")
    refute has_element?(view, "#companies", "East")
    view |> form(search, q: String.duplicate("ż", 64)) |> render_change()
    refute has_element?(view, search <> " [role=alert]")
    view |> form(search, q: "East") |> render_change()
    assert has_element?(view, "#companies", "East")
    assert has_element?(view, "th[aria-sort=ascending] #sort-name")
    view |> element("#sort-name") |> render_click()
    assert has_element?(view, "th[aria-sort=descending] #sort-name")
  end

  test "a long company lookup can be corrected without resetting People", %{conn: conn} do
    given("crm.add_company", %{name: "East"})
    given("crm.add_person", %{name: %{first_name: "Mara"}})
    {:ok, view, _} = live(signed_in(conn), "/people")
    view |> element("#company-browse") |> render_click()

    for term <- [String.duplicate("a", 129), String.duplicate("ż", 65)] do
      render_change(view, "directory:lookup", %{"term" => term})
      assert has_element?(view, "#directory-lookup [role=alert]", "128 bytes")
      assert has_element?(view, "#people", "Mara")
      view |> form("#directory-lookup", term: "East") |> render_change()
      refute has_element?(view, "#directory-lookup [role=alert]")
      assert has_element?(view, "#people-filter", "East")
    end
  end

  test "one busy member cannot evict another member's view", %{conn: conn} do
    session = get_session(signed_in(conn))
    controls = DirectoryControls.default(:company, DirectoryControls.options(:company, true))
    ref = DirectorySnapshots.put(session, "reader", controls)
    first = DirectorySnapshots.put(session, "writer", controls)
    for _ <- 1..2049, do: DirectorySnapshots.put(session, "writer", controls)
    assert DirectorySnapshots.fetch(session, "reader", :company, ref) == {:ok, controls}
    assert DirectorySnapshots.fetch(session, "writer", :company, first) == :invalid
  end
end

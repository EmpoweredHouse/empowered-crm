defmodule CrmWeb.DirectoryCalendarTest do
  use CrmWeb.LiveCase

  alias Crm.DirectoryViews
  alias CrmWeb.{DirectoryControls, DirectorySnapshots, RecordQueryImpl, RecordQueryMock}

  test "a company can be previewed by its change date", %{conn: conn} do
    id = given("crm.add_company", %{name: "Orchid"}, :company_id)
    given("crm.delete_company", %{company_id: id})
    {:ok, v, _} = live(signed_in(conn), "/companies?trash=true")
    click(v, "#layout-calendar")
    click(v, "#calendar-changed")
    assert has_element?(v, "#calendar-month a", "Orchid")
    click(v, "#calendar-month a")
    click(v, "#calendar-next")
    assert has_element?(v, "#company-preview", "Orchid")
    assert has_element?(v, "#calendar-other #destroy-#{id}")
    click(v, "#restore-#{id}")
    assert has_element?(v, "#calendar-month", "No records")
    assert has_element?(v, "#calendar-other", "Other months (0)")
    assert has_element?(v, "#calendar-undated", "Undated (0)")
  end

  for directory <- ~w(companies people) do
    test "#{directory} keeps search, sort and exact page membership across layouts", %{conn: conn} do
      directory = unquote(directory)
      for i <- 100..126, do: add(directory, "Aster #{i}")
      add(directory, "Hidden")
      {:ok, v, _} = live(signed_in(conn), "/" <> directory)
      v |> form("#directory-sort", sort: "name", dir: "desc") |> render_change()
      v |> form("#" <> directory <> "-toolbar-search", q: "Aster") |> render_change()

      for {page, count} <- [{1, 25}, {2, 2}] do
        if page == 2, do: click(v, "[phx-click='directory:next']")
        table = ids(v, "tbody tr")
        assert length(table) == count
        click(v, "#layout-calendar")
        assert ids(v, "#calendar-month article") == table
        assert has_element?(v, "#directory-calendar", "Page #{page} only")
        watch_reads()
        click(v, "#calendar-changed")
        assert ids(v, "#directory-calendar article") == table

        if directory == "companies" do
          for "company-" <> id <- table, do: assert_received({:find, ^id})
        end

        refute_received {:find, _}
        Hammox.stub_with(RecordQueryMock, RecordQueryImpl)
        click(v, "#calendar-next")
        assert ids(v, "#calendar-other article") == table
        click(v, "#layout-board")
        assert ids(v, "#directory-board article") == table
        click(v, "#layout-table")
        assert ids(v, "tbody tr") == table
      end
    end
  end

  test "People uses UTC leap days, keeps nil dates distinct and crosses year boundaries", %{
    conn: conn
  } do
    for name <- ~w(A B C), do: add("people", name)
    member = signed_in(conn, "member-tim", without(["crm.page_companies"]))
    offset = %{~U[2024-03-01 00:30:00Z] | utc_offset: 3600, time_zone: "Etc/GMT-1"}

    Hammox.stub(RecordQueryMock, :read, fn
      actor, "crm.page_people", params ->
        {:ok, [a, b, c]} = RecordQueryImpl.read(actor, "crm.page_people", params)

        {:ok,
         [
           %{a | changed_at: offset},
           %{b | changed_at: ~U[2024-03-01 00:00:00Z]},
           %{c | changed_at: nil}
         ]}

      actor, name, params ->
        RecordQueryImpl.read(actor, name, params)
    end)

    {:ok, v, _} = live(member, month_link(member, ~D[2024-02-01]))
    assert has_element?(v, "#calendar-month time[datetime='2024-02-29']")
    assert has_element?(v, "#calendar-month article", "A")
    assert has_element?(v, "#calendar-other article", "B")
    assert has_element?(v, "#calendar-undated article", "C")
    click(v, "#calendar-next")
    assert has_element?(v, "#calendar-month article", "B")
    click(v, "#calendar-added")
    assert has_element?(v, "#calendar-undated", "Undated (0)")
    {:ok, year, _} = live(member, month_link(member, ~D[2024-12-01]))
    click(year, "#calendar-next")
    assert has_element?(year, "#calendar-title", "January 2025")
    click(year, "#calendar-previous")
    assert has_element?(year, "#calendar-title", "December 2024")
    render_click(year, "directory:month", %{"step" => "2"})
    assert has_element?(year, "#directory-paused")
  end

  test "a denied, stale or malformed change lookup clears the page and preview until retry", %{
    conn: conn
  } do
    id = given("crm.add_company", %{name: "Orchid"}, :company_id)
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies?preview=" <> id)
    click(v, "#layout-calendar")
    click(v, "#calendar-changed")

    for result <- [
          {:error, :outside_scope},
          {:ok, nil},
          {:ok, %{company_id: "other", deleted_at: nil, changed_at: nil}},
          {:ok, %{company_id: id, deleted_at: ~U[2024-01-01 00:00:00Z], changed_at: nil}},
          {:ok, %{company_id: id, deleted_at: nil, changed_at: "bad"}}
        ] do
      Hammox.stub(RecordQueryMock, :read, fn
        _, "crm.find_company", %{company_id: ^id} -> result
        actor, name, params -> RecordQueryImpl.read(actor, name, params)
      end)

      click(v, "#calendar-next")
      assert has_element?(v, "#directory-paused")
      refute render(v) =~ "Orchid"
      refute has_element?(v, "#company-preview, #directory-calendar")
      Hammox.stub_with(RecordQueryMock, RecordQueryImpl)
      click(v, "#directory-retry")
      assert has_element?(v, "#calendar-changed[aria-pressed=true]")
      assert has_element?(v, "#company-preview", "Orchid")
    end

    EhosContract.Auth.Testing.sign_out(
      get_session(member, EhosContract.Auth.Session.session_key())
    )

    send(v.pid, :directory_access)
    refute render(v) =~ "Orchid"
    click(v, "#directory-retry")
    assert has_element?(v, "#directory-paused")
  end

  test "a saved calendar retains only the date choice and requires explicit repair", %{conn: conn} do
    add("people", "Aster")
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/people")
    click(v, "#layout-calendar")
    click(v, "#calendar-changed")
    click(v, "#calendar-next")
    path = assert_patch(v)
    assert path =~ ~r|^/people\?view=[A-Za-z0-9_-]{43}$|
    click(v, "#views-new")
    v |> form("#view-save", name: "Team") |> render_submit()
    {:ok, data} = DirectoryViews.read("member-tim", :person)
    definition = data.views[data.selected]["definition"]
    assert %{"version" => 3, "layout" => "calendar", "date_field" => "changed"} = definition
    assert map_size(definition) == 9
    refute Map.has_key?(definition, "month")
    {:ok, again, _} = live(member, "/people")
    assert has_element?(again, "#calendar-month a", "Aster")
    assert has_element?(again, "#calendar-changed[aria-pressed=true]")

    for bad <- [
          %{"month" => "2024-01"},
          %{"date_field" => nil},
          %{"grouping" => "company"},
          %{"version" => 2}
        ] do
      replace_definition(Map.merge(definition, bad))
      {:ok, broken, _} = live(member, "/people")
      assert has_element?(broken, "#directory-paused")
      refute has_element?(broken, "#view-repair")
      refute render(broken) =~ "Aster"
    end

    replace_definition(%{definition | "date_field" => "removed"})
    {:ok, repair, _} = live(member, "/people")
    assert has_element?(repair, "#view-repair", "calendar date")
    refute render(repair) =~ "Aster"
    click(repair, "#view-cancel")
    assert has_element?(repair, "#directory-paused")
    click(repair, "#directory-retry")
    click(repair, "#view-confirm")
    assert has_element?(repair, "#people", "Aster")
  end

  test "a refused change read on save clears the calendar without creating a view", %{conn: conn} do
    add("companies", "Aster")
    {:ok, v, _} = live(signed_in(conn), "/companies")
    click(v, "#layout-calendar")
    click(v, "#calendar-changed")
    click(v, "#views-new")

    Hammox.stub(RecordQueryMock, :read, fn
      _, "crm.find_company", _ -> {:error, :outside_scope}
      actor, name, params -> RecordQueryImpl.read(actor, name, params)
    end)

    v |> form("#view-save", name: "Team") |> render_submit()
    assert has_element?(v, "#directory-paused")
    refute render(v) =~ "Aster"
    assert {:ok, %{views: views}} = DirectoryViews.read("member-tim", :company)
    assert views == %{}
  end

  test "erasure clears a saved calendar and invalidates its temporary month", %{conn: conn} do
    add("people", "Aster")
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/people")
    click(v, "#layout-calendar")
    click(v, "#views-new")
    v |> form("#view-save", name: "Private dates") |> render_submit()
    click(v, "#calendar-next")
    path = assert_patch(v)

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "member-tim",
               actor: EhosContract.Actor.system(:mail_sync)
             )

    send(v.pid, :directory_access)
    refute render(v) =~ "Aster"
    refute render(v) =~ "Private dates"
    assert DirectoryViews.read("member-tim", :person) == :invalid
    {:ok, old, _} = live(member, path)
    assert has_element?(old, "#directory-paused")
    refute has_element?(old, "#directory-calendar")
  end

  defp replace_definition(definition) do
    {:ok, data} = DirectoryViews.read("member-tim", :person)
    changed = put_in(data, [:views, data.selected, "definition"], definition)
    assert :ok = DirectoryViews.write("member-tim", :person, changed)
  end

  defp month_link(member, month) do
    c = DirectoryControls.default(:person, DirectoryControls.options(:person, false))

    ref =
      DirectorySnapshots.put(get_session(member), "member-tim", %{
        c
        | layout: "calendar",
          date_field: "changed",
          month: month
      })

    "/people?view=" <> ref
  end

  defp watch_reads do
    parent = self()

    Hammox.stub(RecordQueryMock, :read, fn actor, name, params ->
      if name == "crm.find_company", do: send(parent, {:find, params.company_id})
      RecordQueryImpl.read(actor, name, params)
    end)
  end

  defp ids(view, selector),
    do:
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("id")

  defp click(v, selector), do: v |> element(selector) |> render_click()
  defp add("companies", name), do: given("crm.add_company", %{name: name})
  defp add("people", name), do: given("crm.add_person", %{name: %{first_name: name}})
end

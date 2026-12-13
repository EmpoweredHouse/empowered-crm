defmodule CrmWeb.PrivateViewsTest do
  use CrmWeb.LiveCase
  alias Crm.UnreadableViews

  test "a named view restores layout and sort without search and stays private", %{conn: conn} do
    given("crm.add_company", %{name: "North"})
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies")
    v |> element("#directory-fields") |> render_click()
    v |> element("#column-domain") |> render_click()
    v |> form("#directory-sort", sort: "name", dir: "desc") |> render_change()
    v |> form("#companies-toolbar-search", q: "temporary") |> render_change()
    save(v, "Private shortlist")
    {:ok, again, html} = live(signed_in(conn), "/companies")
    assert html =~ "Private shortlist"
    assert has_element?(again, "#companies", "North")
    assert has_element?(again, "#directory-sort option[value=desc][selected]")
    refute has_element?(again, "#sort-domain")

    id =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-view-id]")
      |> LazyHTML.attribute("data-view-id")
      |> hd()

    {:ok, other, _} = live(signed_in(conn, "other"), "/companies")
    refute render_click(other, "views:open", %{"id" => id}) =~ "Private shortlist"
    assert has_element?(other, "#sort-domain")
    assert has_element?(again, "[role=status]", "Page 1")
  end

  test "losing company access pauses People until explicit repair", %{conn: conn} do
    given("crm.add_person", %{name: %{first_name: "Mira"}})
    {:ok, v, _} = live(signed_in(conn), "/people")
    save(v, "By company")
    limited = signed_in(conn, "member-tim", without(["crm.page_companies"]))
    {:ok, p, _} = live(limited, "/people")
    assert has_element?(p, "#view-repair")
    refute has_element?(p, "#people")
    p |> element("#view-cancel") |> render_click()
    {:ok, p, _} = live(limited, "/people")
    assert has_element?(p, "#view-repair")
    p |> element("#view-confirm") |> render_click()
    assert has_element?(p, "#people", "Mira")
    refute has_element?(p, "#sort-company")
  end

  test "an evicted snapshot cannot retry or revive the saved query implicitly", %{conn: conn} do
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies")
    save(v, "Recent")
    assert_patch(v, "/companies")
    v |> form("#companies-toolbar-search", q: "temporary") |> render_change()
    url = assert_patch(v)
    assert url =~ "/companies?view="
    session = get_session(member)

    controls =
      CrmWeb.DirectoryControls.default(
        :company,
        CrmWeb.DirectoryControls.options(:company, false)
      )

    for _ <- 1..129, do: CrmWeb.DirectorySnapshots.put(session, "member-tim", controls)
    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    v |> element("#directory-retry") |> render_click()
    assert has_element?(v, "#directory-paused")
    v |> element("[data-view-id]") |> render_click()
    refute has_element?(v, "#directory-paused")
    refute render(v) =~ "value=\"temporary\""
    {:ok, old, _} = live(member, url)
    assert has_element?(old, "#directory-paused")
  end

  test "only one competing update wins and a stale delete cannot erase it", %{conn: conn} do
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies")
    save(v, "Original")
    {:ok, other, _} = live(member, "/companies")
    {:ok, stale, _} = live(member, "/companies")
    stale |> element("#views-delete") |> render_click()
    for tab <- [v, other], do: tab |> element("#views-update") |> render_click()
    v |> form("#view-save", name: "Winner") |> render_submit()
    other |> form("#view-save", name: "Lost") |> render_submit()
    stale |> element("#view-delete-confirm") |> render_click()
    assert has_element?(other, "#directory-paused")
    assert has_element?(stale, "#directory-paused")
    {:ok, again, _} = live(member, "/companies")
    assert has_element?(again, "[data-view-id]", "Winner")
    again |> element("#views-delete") |> render_click()
    again |> element("#view-delete-confirm") |> render_click()
    refute has_element?(again, "[data-view-id]")
  end

  test "a revoked session and erasure clear the menu and invalidate edits and links", %{
    conn: conn
  } do
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/people")
    save(v, "Encrypted")

    EhosContract.Auth.Testing.sign_out(
      get_session(member, EhosContract.Auth.Session.session_key())
    )

    send(v.pid, :directory_access)
    refute render(v) =~ "Encrypted"
    fresh = signed_in(conn)
    {:ok, v, _} = live(fresh, "/people")
    v |> form("#people-toolbar-search", q: "session") |> render_change()
    path = assert_patch(v)
    v |> element("#views-update") |> render_click()
    {:ok, before} = Crm.DirectoryViews.read("member-tim", :person)

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "member-tim",
               actor: EhosContract.Actor.system(:mail_sync)
             )

    send(v.pid, :directory_access)
    refute render(v) =~ "Encrypted"
    assert Crm.DirectoryViews.write("member-tim", :person, before) == :invalid
    assert Crm.DirectoryViews.read("member-tim", :person) == :invalid

    assert CrmWeb.DirectorySnapshots.fetch(
             get_session(fresh),
             "member-tim",
             :person,
             URI.decode_query(URI.parse(path).query)["view"]
           ) == :invalid

    {:ok, old, _} = live(fresh, path)
    assert has_element?(old, "#directory-paused")
    refute render(old) =~ "Encrypted"
  end

  test "only the typed definition is retained and logs omit names and operands", %{conn: conn} do
    member = signed_in(conn)
    leaf = %{id: "3", field: "job_title", op: "contains", value: "OperandXYZ", currency: ""}
    tree = %{id: "1", join: "and", children: [%{id: "2", join: "or", children: [leaf]}]}

    c = %CrmWeb.DirectoryControls{
      kind: :person,
      columns: ["name"],
      filter: tree,
      q: "TemporaryXYZ",
      page: 2
    }

    ref = CrmWeb.DirectorySnapshots.put(get_session(member), "member-tim", c)

    logs =
      ExUnit.CaptureLog.capture_log(fn ->
        {:ok, v, _} = live(member, "/people?view=" <> ref)
        save(v, "NameXYZ")
        assert has_element?(v, "[role=status]", "Page 1")
      end)

    assert Phoenix.Logger.filter_values(%{"name" => "NameXYZ", "filter" => "OperandXYZ"}) == %{
             "name" => "[FILTERED]",
             "filter" => "[FILTERED]"
           }

    for value <- ~w(NameXYZ OperandXYZ TemporaryXYZ), do: refute(logs =~ value)
    [[sealed]] = Crm.Repo.query!("SELECT sealed FROM directory_views").rows
    refute inspect(sealed) =~ "NameXYZ"
    refute inspect(sealed) =~ "OperandXYZ"
    {:ok, data} = Crm.DirectoryViews.read("member-tim", :person)
    definition = data.views[data.selected]["definition"]

    assert definition == %{
             "version" => 1,
             "layout" => "table",
             "columns" => ["name"],
             "sort" => "name",
             "dir" => "asc",
             "company" => nil,
             "trash" => false,
             "filter" => %{
               "join" => "and",
               "children" => [
                 %{
                   "join" => "or",
                   "children" => [
                     %{
                       "field" => "job_title",
                       "type" => "text",
                       "op" => "contains",
                       "value" => "OperandXYZ",
                       "currency" => ""
                     }
                   ]
                 }
               ]
             }
           }

    for bad <- [
          %{"version" => 2},
          %{"layout" => "unknown"},
          %{"filter" => 42},
          %{"filter" => %{"join" => "or", "children" => [nil]}},
          %{"dir" => "sideways"},
          %{"extra" => true}
        ] do
      {:ok, fresh} = Crm.DirectoryViews.read("member-tim", :person)
      changed = put_in(fresh, [:views, data.selected, "definition"], Map.merge(definition, bad))
      assert :ok = Crm.DirectoryViews.write("member-tim", :person, changed)
      {:ok, p, _} = live(member, "/people")
      assert has_element?(p, "#directory-paused")
      refute has_element?(p, "#view-repair")
    end
  end

  test "a deleted company pauses the saved selection until the reference works again", %{
    conn: conn
  } do
    id = given("crm.add_company", %{name: "Reference label"}, :company_id)
    given("crm.add_person", %{name: %{first_name: "Mira"}, company_id: id})
    given("crm.add_person", %{name: %{first_name: "Other"}})
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/people")
    v |> form("#people-filter", company: id) |> render_change()
    save(v, "Qualified")
    {:ok, stored} = Crm.DirectoryViews.read("member-tim", :person)
    refute inspect(stored) =~ "Reference label"
    given("crm.delete_company", %{company_id: id})
    {:ok, p, _} = live(member, "/people")
    assert has_element?(p, "#directory-paused")
    refute has_element?(p, "#people")
    given("crm.restore_company", %{company_id: id})
    p |> element("#directory-retry") |> render_click()
    assert has_element?(p, "#people", "Mira")
    refute has_element?(p, "#people", "Other")

    {:ok, denied, html} =
      live(signed_in(conn, "member-tim", without(["crm.find_person"])), "/people")

    refute html =~ "Qualified"
    refute has_element?(denied, "#views-new")
  end

  test "concurrent first saves compare the same collection revision" do
    attempts =
      for name <- ["East", "West"] do
        Task.async(fn ->
          id = Ecto.UUID.generate()

          Crm.DirectoryViews.write("parallel", :company, %{
            revision: nil,
            selected: id,
            views: %{id => %{"name" => name, "definition" => %{}}}
          })
        end)
      end

    assert Enum.sort(Task.await_many(attempts)) == [:invalid, :ok]
    {:ok, stored} = Crm.DirectoryViews.read("parallel", :company)
    assert map_size(stored.views) == 1
  end

  test "a missing nested field needs consent and preserves valid siblings", %{conn: conn} do
    given("crm.add_person", %{name: %{first_name: "Mira"}, job_title: "Lead"})
    given("crm.add_person", %{name: %{first_name: "Eli"}, job_title: "Director"})
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/people")
    save(v, "Roles")
    {:ok, data} = Crm.DirectoryViews.read("member-tim", :person)

    leaf = %{
      "field" => "job_title",
      "type" => "text",
      "op" => "eq",
      "value" => "Lead",
      "currency" => ""
    }

    nested = %{
      "join" => "and",
      "children" => [
        %{
          "join" => "or",
          "children" => [
            %{leaf | "field" => "retired", "value" => "hidden", "op" => "contains"},
            %{
              leaf
              | "field" => "retired_money",
                "type" => "money",
                "op" => "gt",
                "value" => "45",
                "currency" => "EUR"
            }
          ]
        },
        leaf
      ]
    }

    changed = put_in(data, [:views, data.selected, "definition", "filter"], nested)
    assert Crm.DirectoryViews.write("member-tim", :person, changed) == :ok
    {:ok, p, _} = live(member, "/people")
    refute has_element?(p, "#people")
    assert has_element?(p, "#view-repair")
    refute render(p) =~ "value=\"hidden\""
    p |> element("#view-cancel") |> render_click()
    {:ok, cancelled} = Crm.DirectoryViews.read("member-tim", :person)
    assert cancelled.views == changed.views
    p |> element("[data-view-id]") |> render_click()
    p |> element("#view-confirm") |> render_click()
    assert has_element?(p, "#people", "Mira")
    refute has_element?(p, "#people", "Eli")
  end

  test "a future collection pauses Companies until a temporary default is requested", %{
    conn: conn
  } do
    given("crm.add_company", %{name: "North"})
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies")
    save(v, "Private")
    future = UnreadableViews.future("member-tim", :company)
    [revision, original] = UnreadableViews.replace("member-tim", :company, future)
    {:ok, p, _} = live(member, "/companies")
    assert has_element?(p, "#directory-paused")
    refute has_element?(p, "#companies")
    p |> element("#directory-retry") |> render_click()
    refute has_element?(p, "#companies")
    p |> element("#directory-default") |> render_click()
    assert has_element?(p, "#companies", "North")
    assert has_element?(p, "#views-off")
    refute has_element?(p, "#views-new")
    render_click(p, "views:new", %{})
    render_click(p, "views:save", %{"name" => "Replacement"})
    render_click(p, "views:all", %{})
    p |> form("#companies-toolbar-search", q: "Nor") |> render_change()
    assert has_element?(p, "#companies", "North")
    p |> element("#layout-board") |> render_click()
    assert has_element?(p, "#directory-board", "North")
    assert UnreadableViews.row("member-tim", :company) == [[revision, future]]
    {:ok, next, _} = live(member, "/companies")
    assert has_element?(next, "#directory-paused")
    {:ok, other, _} = live(signed_in(conn, "member-ann"), "/companies")
    assert has_element?(other, "#views-new")
    UnreadableViews.replace("member-tim", :company, original)
    p |> element("#directory-retry") |> render_click()
    assert has_element?(p, "[data-view-id][aria-pressed=true]", "Private")
  end

  test "damaged People preferences cannot restore missing grants or survive revocation and erasure",
       %{conn: conn} do
    given("crm.add_person", %{name: %{first_name: "Mira"}})
    {:ok, v, _} = live(signed_in(conn), "/people")
    save(v, "Private")
    UnreadableViews.replace("member-tim", :person, %{"broken" => true})
    before = UnreadableViews.row("member-tim", :person)
    denied = signed_in(conn, "member-tim", without(["crm.page_people"]))
    {:ok, blocked, _} = live(denied, "/people")
    refute has_element?(blocked, "#directory-default")
    render_click(blocked, "directory-default", %{})
    refute has_element?(blocked, "#people")
    member = signed_in(conn, "member-tim", without(["crm.page_companies"]))
    {:ok, p, _} = live(member, "/people")
    refute has_element?(p, "#people")
    p |> element("#directory-default") |> render_click()
    assert has_element?(p, "#people", "Mira")
    refute has_element?(p, "#people-filter")

    EhosContract.Auth.Testing.sign_out(
      get_session(member, EhosContract.Auth.Session.session_key())
    )

    send(p.pid, :directory_access)
    refute has_element?(p, "#people")
    {:ok, again, _} = live(signed_in(conn), "/people")
    again |> element("#directory-default") |> render_click()

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "member-tim",
               actor: EhosContract.Actor.system(:mail_sync)
             )

    send(again.pid, :directory_access)
    render_click(again, "directory-default", %{})
    refute has_element?(again, "#people")
    refute has_element?(again, "#directory-default")
    assert UnreadableViews.row("member-tim", :person) == before
  end

  test "an unavailable key version offers no temporary list", %{conn: conn} do
    member = signed_in(conn)
    {:ok, v, _} = live(member, "/companies")
    save(v, "Private")
    [[_, sealed]] = UnreadableViews.row("member-tim", :company)
    UnreadableViews.replace("member-tim", :company, Map.update!(sealed, "k", &(&1 + 1)))
    {:ok, denied, _} = live(member, "/companies")
    assert has_element?(denied, "#directory-paused")
    refute has_element?(denied, "#directory-default")
    refute render(denied) =~ "reopen a saved view above"
    render_click(denied, "directory-default", %{})
    refute has_element?(denied, "#companies")
  end

  defp save(v, name) do
    v |> element("#views-new") |> render_click()
    assert has_element?(v, "#view-warning", "personal data")
    v |> form("#view-save", name: name) |> render_submit()
    assert has_element?(v, "[data-view-id]", name)
  end
end

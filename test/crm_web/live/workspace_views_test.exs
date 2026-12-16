defmodule CrmWeb.Live.WorkspaceViewsTest do
  use CrmWeb.LiveCase

  @definition ~s|{"columns":["name","domain"],"dir":"asc","filter":{"field":"domain_name","op":"unknown"},"sort":"name","version":1}|

  defp click(view, selector), do: view |> element(selector) |> render_click()
  defp confirm(view), do: view |> form("#workspace-review") |> render_submit()

  test "publish, open under viewer grants, confirm revision, invalidate, withdraw", %{conn: conn} do
    given("crm.add_company", %{name: "North"})
    {:ok, writer, _} = live(signed_in(conn), "/companies")
    click(writer, "#workspace-menu")
    click(writer, "#workspace-publish")
    assert has_element?(writer, "#workspace-confirm")
    confirm(writer)
    assert has_element?(writer, "#workspace-current", "revision 1")
    {:ok, reader, _} = live(signed_in(conn, "ben", without(["crm.page_people"])), "/companies")
    click(reader, "#workspace-menu")
    click(reader, "[phx-click='workspace:open']")
    assert has_element?(reader, "#companies", "North")
    refute has_element?(reader, "[phx-click='workspace:withdraw']")
    click(reader, "#layout-board")
    assert has_element?(reader, "#layout-board[aria-pressed=true]")
    writer |> form("#directory-sort", sort: "name", dir: "desc") |> render_change()
    click(writer, "[phx-click='workspace:revise']")
    assert has_element?(writer, "#workspace-review", "may show more")
    confirm(writer)
    assert has_element?(writer, "#workspace-current", "revision 2")
    send(reader.pid, :directory_access)
    assert has_element?(reader, "#directory-paused")
    refute render(reader) =~ "North"
    click(reader, "#workspace-menu")
    click(reader, "[phx-click='workspace:open']")
    assert has_element?(reader, "#workspace-current", "revision 2")
    click(writer, "[phx-click='workspace:withdraw']")
    confirm(writer)
    send(reader.pid, :directory_access)
    assert has_element?(reader, "#directory-paused")
    refute render(reader) =~ "North"
    click(reader, "#directory-retry")
    assert has_element?(reader, "#directory-paused")
  end

  test "a viewer recomputes missing domains and keeps their own layout and private selection", %{
    conn: conn
  } do
    given("crm.add_company", %{
      name: "Hidden",
      domain_name: %{primary_link_url: "https://example.test"}
    })

    given("crm.publish_workspace_view", %{kind: "company", definition: @definition})
    given("crm.add_company", %{name: "New entry"})
    {:ok, v, _} = live(signed_in(conn, "ben"), "/companies")
    click(v, "#layout-board")
    click(v, "#views-new")
    v |> form("#view-save", name: "Private shortlist") |> render_submit()
    before = Crm.DirectoryViews.read("ben", :company)
    click(v, "#workspace-menu")
    click(v, "[phx-click='workspace:open']")
    assert render(v) =~ "New entry"
    refute render(v) =~ "Hidden"
    assert has_element?(v, "#layout-board[aria-pressed=true]")
    assert before == Crm.DirectoryViews.read("ben", :company)

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "member-tim",
               actor: EhosContract.Actor.system(:mail_sync)
             )

    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    refute render(v) =~ "New entry"
  end

  test "no private search is silently dropped", %{conn: conn} do
    {:ok, v, _} = live(signed_in(conn), "/people")
    v |> form("#people-toolbar-search", q: "Private") |> render_change()
    click(v, "#workspace-menu")
    click(v, "#workspace-publish")
    refute has_element?(v, "#workspace-confirm")
    assert has_element?(v, "#workspace-views [role=alert]")
  end

  test "revocation removes results and prevents recovery under a different subject", %{conn: conn} do
    given("crm.add_company", %{name: "North"})
    signed = signed_in(conn)
    {:ok, v, _} = live(signed, "/companies")
    click(v, "#workspace-menu")
    click(v, "#workspace-publish")

    token = token(v)

    confirm(v)
    assert has_element?(v, "#workspace-current")
    before = Crm.Repo.aggregate(EhosContract.Event, :count)
    {:ok, again, _} = live(signed, "/companies")
    render_change(again, "workspace:recover", %{"submission" => token})
    confirm(again)
    assert has_element?(again, "#workspace-current")
    {:ok, other, _} = live(signed_in(conn, "ben"), "/companies")
    render_change(other, "workspace:recover", %{"submission" => token})
    refute has_element?(other, "#workspace-confirm")
    assert before == Crm.Repo.aggregate(EhosContract.Event, :count)

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    send(v.pid, :directory_access)
    assert has_element?(v, "#directory-paused")
    refute render(v) =~ "North"
    refute has_element?(v, "#workspace-current")
  end

  test "a relationship loss allows only an explicit author replacement", %{conn: conn} do
    given("crm.publish_workspace_view", %{
      kind: "person",
      definition:
        ~s|{"columns":["name","company"],"dir":"asc","filter":{"field":"company_id","op":"unknown"},"sort":"company","version":1}|
    })

    {:ok, author, _} =
      live(signed_in(conn, "member-tim", without(["crm.page_companies"])), "/people")

    click(author, "#workspace-menu")
    refute has_element?(author, "[phx-click='workspace:open']")
    click(author, "[phx-click='workspace:revise']")
    assert has_element?(author, "#workspace-review", "may show more")
    click(author, "[phx-click='workspace:cancel']")
    refute has_element?(author, "#workspace-current")
    click(author, "[phx-click='workspace:revise']")
    confirm(author)
    assert has_element?(author, "#workspace-current", "revision 2")
  end

  defp token(view) do
    render(view)
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#workspace-review input")
    |> LazyHTML.attribute("value")
    |> hd()
  end

  defp action(op, id), do: "[phx-click='workspace:#{op}'][phx-value-id='#{id}']"

  # Retry only if the two real publications straddle a UUID timestamp boundary.
  defp publications do
    first = publish("asc")
    second = publish("desc")

    if String.slice(first, 0, 8) == String.slice(second, 0, 8),
      do: [first, second],
      else: [publish("asc"), second]
  end

  defp publish(dir) do
    given(
      "crm.publish_workspace_view",
      %{kind: "company", definition: String.replace(@definition, "asc", dir)},
      :workspace_view_id
    )
  end

  test "a recovered withdrawal hides unavailable dependencies and requires the current grant", %{
    conn: conn
  } do
    given("crm.publish_workspace_view", %{
      kind: "person",
      definition:
        ~s|{"columns":["name","company"],"dir":"asc","filter":{"field":"company_id","op":"unknown"},"sort":"company","version":1}|
    })

    {:ok, writer, _} = live(signed_in(conn), "/people")
    click(writer, "#workspace-menu")
    click(writer, "[phx-click='workspace:withdraw']")
    assert has_element?(writer, "#workspace-review", "Company ID is missing")
    original = token(writer)

    {:ok, denied, _} =
      live(signed_in(conn, "member-tim", without(["crm.withdraw_workspace_view"])), "/people")

    render_change(denied, "workspace:recover", %{"submission" => original})
    refute has_element?(denied, "#workspace-confirm")

    {:ok, restricted, _} =
      live(
        signed_in(
          conn,
          "member-tim",
          without(["crm.page_companies", "crm.revise_workspace_view"])
        ),
        "/people"
      )

    render_change(restricted, "workspace:recover", %{"submission" => original})
    assert has_element?(restricted, "#workspace-review", "Definition unavailable")
    refute has_element?(restricted, "#workspace-review", "Company")
    refute has_element?(restricted, "[phx-click='workspace:revise']")
    confirm(restricted)
    click(restricted, "#workspace-menu")
    refute has_element?(restricted, "[phx-click='workspace:withdraw']")
  end

  test "same-prefix publications keep distinct targets through cancellation, recovery and withdrawal",
       %{conn: conn} do
    [first, second] = publications()
    assert String.slice(first, 0, 8) == String.slice(second, 0, 8)
    signed = signed_in(conn)
    {:ok, v, _} = live(signed, "/companies")
    click(v, "#workspace-menu")

    [one, two] =
      for id <- [first, second] do
        v
        |> element(action("open", id))
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.trim()
        |> String.replace_prefix("Open ", "")
      end

    refute one == two

    for {id, name} <- [{first, one}, {second, two}], op <- ["revise", "withdraw"] do
      assert has_element?(v, action(op, id) <> "[aria-label*='#{name}']")
    end

    click(v, action("revise", first))
    assert has_element?(v, "#workspace-review", one)
    assert has_element?(v, "#workspace-review", "Domain is missing")
    click(v, "[phx-click='workspace:cancel']")
    refute has_element?(v, "#workspace-confirm")
    click(v, action("withdraw", second))
    original = token(v)
    {:ok, again, _} = live(signed, "/companies")
    render_change(again, "workspace:recover", %{"submission" => original})
    assert has_element?(again, "#workspace-review", two)
    assert has_element?(again, "#workspace-review", "descending")
    confirm(again)
    click(again, "#workspace-menu")
    assert has_element?(again, action("open", first), one)
    refute has_element?(again, action("open", second))
    click(again, action("open", first))
    assert has_element?(again, "#workspace-current", one)
    refute has_element?(again, "#workspace-publish")
    refute has_element?(again, action("revise", first))
    again |> form("#directory-sort", sort: "name", dir: "desc") |> render_change()
    assert has_element?(again, "#workspace-current", "Local changes")
    click(again, action("revise", first))
    assert has_element?(again, "#workspace-review", one)
    replacement = token(again)
    {:ok, recovered, _} = live(signed, "/companies")
    render_change(recovered, "workspace:recover", %{"submission" => replacement})
    assert has_element?(recovered, "#workspace-review", one)
    assert has_element?(recovered, "#workspace-review", "ascending")
    assert has_element?(recovered, "#workspace-review", "descending")
    confirm(recovered)
    assert has_element?(recovered, "#workspace-current", "revision 2")
    refute has_element?(recovered, "#workspace-current", "Local changes")
    send(again.pid, :directory_access)
    assert has_element?(again, "#directory-paused")
  end

  test "stale confirmation and reconnect cannot move a withdrawal to the newer revision", %{
    conn: conn
  } do
    id =
      given(
        "crm.publish_workspace_view",
        %{kind: "company", definition: @definition},
        :workspace_view_id
      )

    signed = signed_in(conn)
    {:ok, v, _} = live(signed, "/companies")
    click(v, "#workspace-menu")
    click(v, action("withdraw", id))
    original = token(v)

    given("crm.revise_workspace_view", %{
      workspace_view_id: id,
      expected_revision: 1,
      definition: String.replace(@definition, "asc", "desc")
    })

    before = Crm.Repo.aggregate(EhosContract.Event, :count)
    confirm(v)
    refute has_element?(v, "#workspace-confirm")
    {:ok, again, _} = live(signed, "/companies")
    render_change(again, "workspace:recover", %{"submission" => original})
    refute has_element?(again, "#workspace-confirm")
    assert before == Crm.Repo.aggregate(EhosContract.Event, :count)
  end
end

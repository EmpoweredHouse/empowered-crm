defmodule CrmWeb.IndustriesTest do
  use CrmWeb.LiveCase
  @path "/settings/accounts?section=industries"
  @read "crm.get_industry_tree"
  @admin [
    @read
    | ~w(crm.add_industry crm.rename_industry crm.move_industry crm.archive_industry crm.restore_industry)
  ]

  defp click(view, selector), do: view |> element(selector) |> render_click()

  defp submit(view, params \\ %{}),
    do: view |> form("#industry-editor", params) |> render_submit()

  defp pick(view, name), do: view |> element("button[phx-click=pick]", name) |> render_click()
  defp edit(view, op), do: click(view, "#industry-detail button[phx-value-op=#{op}]")

  defp start(conn) do
    {:ok, view, _} = live(signed_in(conn, "admin", @admin), @path)
    click(view, "#new-industry")
    assert submit(view, %{name: "Manufacturing"}) =~ "Industry added"
    edit(view, "add")
    assert submit(view, %{name: "Pharmaceutical"}) =~ "Industry added"
    view
  end

  test "read access permits browsing, search and expansion but no edits", %{conn: conn} do
    start(conn)
    reader = signed_in(conn, "reader", [@read])
    {:ok, settings, _} = live(reader, "/settings/accounts")
    assert has_element?(settings, "a[href='#{@path}']", "Industries")
    {:ok, v, _} = live(reader, @path)
    assert has_element?(v, "p", "Read only")
    refute has_element?(v, "button[phx-click=edit]")
    click(v, "button[aria-label='Collapse Manufacturing']")
    refute has_element?(v, "button", "Pharmaceutical")
    v |> form("#industry-filter", q: "PHARM") |> render_change()
    assert has_element?(v, "button", "Pharmaceutical")
    assert pick(v, "Pharmaceutical") =~ "Manufacturing / Pharmaceutical"
    refute has_element?(v, "button[phx-click=edit]")
    {:ok, _, html} = live(signed_in(conn, "other", ["crm.add_industry"]), @path)
    assert html =~ "need permission"
    refute html =~ "Pharmaceutical"
  end

  test "losing the session clears an open confirmation and a fresh reader can recover", %{
    conn: conn
  } do
    start(conn)
    admin = signed_in(conn, "second-admin", [@read, "crm.archive_industry"])
    {:ok, v, _} = live(admin, @path)
    pick(v, "Manufacturing")
    refute has_element?(v, "#new-industry")
    edit(v, "archive")
    before = Crm.Repo.aggregate("ehos_contract_events", :count)

    EhosContract.Auth.Testing.sign_out(
      get_session(admin, EhosContract.Auth.Session.session_key())
    )

    html = submit(v)
    refute html =~ "Pharmaceutical"
    assert html =~ "need permission"
    assert Crm.Repo.aggregate("ehos_contract_events", :count) == before
    {:ok, reader, _} = live(signed_in(conn, "second-admin", [@read]), @path)
    assert has_element?(reader, "button", "Pharmaceutical")
    refute has_element?(reader, "button[phx-click=edit]")
  end

  test "archive preview, cancel and individual restore", %{conn: conn} do
    v = start(conn)
    pick(v, "Manufacturing")
    edit(v, "archive")
    assert has_element?(v, "#industry-editor li", "Manufacturing / Pharmaceutical")
    assert has_element?(v, "#industry-editor", "counts are unavailable")
    click(v, "#industry-editor button[type=button]")
    refute has_element?(v, "#industry-editor")
    edit(v, "archive")
    assert submit(v) =~ "Branch archived"
    pick(v, "Pharmaceutical")
    edit(v, "restore")
    assert submit(v) =~ "active parent"
    pick(v, "Manufacturing")
    edit(v, "restore")
    assert submit(v) =~ "Industry restored"
    pick(v, "Pharmaceutical")
    assert has_element?(v, "#industry-detail", "Hidden from new choices")
    edit(v, "restore")
    assert submit(v) =~ "Industry restored"
  end

  test "a stale archive cannot include a changed branch without another review", %{conn: conn} do
    a = start(conn)
    {:ok, b, _} = live(signed_in(conn, "admin-b", @admin), @path)
    pick(b, "Manufacturing")
    edit(b, "archive")
    edit(a, "rename")
    assert submit(a, %{name: "Medicine"}) =~ "Industry renamed"
    assert submit(b) =~ "Review the latest version"
    refute has_element?(b, "#industry-editor")
    assert has_element?(b, "button", "Medicine")
    pick(b, "Medicine")
    edit(b, "move")
    assert submit(b, %{parent: ""}) =~ "Branch moved"
    click(b, "#new-industry")
    assert submit(b, %{name: " medicine "}) =~ "distinct normalized names"
    assert submit(b, %{name: "Retail"}) =~ "Industry added"
  end
end

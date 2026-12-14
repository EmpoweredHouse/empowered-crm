defmodule CrmWeb.CustomFieldsLiveTest do
  use CrmWeb.LiveCase
  @path "/settings/accounts?section=fields"
  @admin ~w(crm.define_custom_field crm.revise_custom_field crm.archive_custom_field crm.custom_field_dependencies)
  @member ~w(crm.list_custom_fields crm.find_custom_field crm.list_companies crm.find_company)
  test "a field manager with independent reads manages versions without mailbox grants", %{
    conn: conn
  } do
    {:ok, v, html} = live(signed_in(conn, "manager", @admin ++ @member), @path)
    assert html =~ "Exclude personal data"
    refute html =~ "Mail and calendar"

    v
    |> form("form[id^=field-editor]",
      field: %{name: "Tier", key: "tier", description: "Grouping", max_length: "35"}
    )
    |> render_submit()

    assert render(v) =~ "Version 1 saved"
    v |> form("form[id^=field-editor]", field: %{name: "Account tier"}) |> render_submit()
    assert render(v) =~ "Version 2 saved"
    v |> element("button", "Older") |> render_click()
    assert has_element?(v, "input[value=Tier]")
    v |> element("button", "Newer") |> render_click()
    v |> element("button", "Archive field") |> render_click()
    v |> element("button", "Confirm archive") |> render_click()
    assert render(v) =~ "Version 3 saved"
    refute has_element?(v, "button", "Save new version")
  end

  test "neither role alone opens the editor", %{conn: conn} do
    for grants <- [@admin, @member] do
      {:ok, v, _} = live(signed_in(conn, "limited", grants), @path)
      refute has_element?(v, "form[id^=field-editor]")
    end
  end

  for {kind, path, action} <- [
        {"company", "/companies", "crm.add_company"},
        {"person", "/people", "crm.add_person"}
      ] do
    test "#{kind} keeps selected fields visible across pages and reviews both definitions", %{
      conn: conn
    } do
      kind = unquote(kind)
      path = unquote(path)
      given(unquote(action), if(kind == "person", do: %{}, else: %{name: "North"}))
      fields = for i <- 1..22, do: define_column(kind, i)
      [{first, one}, {removed, two} | _] = Enum.sort(fields)
      {last, other} = Enum.max(fields)
      signed = signed_in(conn)
      {:ok, v, _} = live(signed, path)
      click(v, "#workspace-menu")
      assert choice_count(v) == 20
      click(v, column(first))
      click(v, column(removed))
      click(v, "[phx-click='workspace:fields']")
      assert choice_count(v) == 2
      assert has_element?(v, column(first) <> "[aria-pressed=true]", one)
      click(v, column(removed))
      refute has_element?(v, column(removed))
      click(v, column(last))
      click(v, "#workspace-publish")
      assert has_element?(v, "#workspace-review", other <> ", " <> one)
      refute has_element?(v, "#workspace-review", two)
      refute has_element?(v, "#workspace-review", "Custom field ")
      token = review_token(v)

      {:ok, limited, _} =
        live(signed_in(conn, "member-tim", without(["crm.find_custom_field"])), path)

      render_change(limited, "workspace:recover", %{"submission" => token})
      refute render(limited) =~ one
      refute has_element?(limited, "#workspace-confirm")
      {:ok, recovered, _} = live(signed, path)
      render_change(recovered, "workspace:recover", %{"submission" => token})
      assert has_element?(recovered, "#workspace-review", other <> ", " <> one)
      recovered |> form("#workspace-review") |> render_submit()
      assert has_element?(recovered, "th", one)
      assert has_element?(recovered, "th", other)
      refute has_element?(recovered, "th", two)
      assert dependency(first) == :blocked
      assert dependency(removed) == :clear
      click(recovered, column(first))
      click(recovered, "[phx-click='workspace:revise']")
      assert has_element?(recovered, "#workspace-review div p", other <> ", " <> one)
      assert has_element?(recovered, "#workspace-review > p", other)
      refute has_element?(recovered, "#workspace-review > p", one)
      recovered |> form("#workspace-review") |> render_submit()
      assert dependency(first) == :clear
      assert dependency(last) == :blocked
    end

    test "#{kind} rejects stale confirmation and retains an unavailable selection until removal",
         %{conn: conn} do
      {id, original} = define_column(unquote(kind), 1)
      {other, kept} = define_column(unquote(kind), 2)
      {:ok, v, _} = live(signed_in(conn), unquote(path))
      click(v, "#workspace-menu")
      click(v, column(id))
      click(v, column(other))
      click(v, "#workspace-publish")
      assert has_element?(v, "#workspace-review", original)

      given("crm.revise_custom_field", %{
        field_id: id,
        expected_version: 1,
        name: "Revised region",
        constraints: "{}",
        read_scope: "explicit_grants",
        edit_scope: "explicit_grants"
      })

      v |> form("#workspace-review") |> render_submit()
      refute has_element?(v, "#workspace-confirm")
      assert dependency(id) == :clear
      click(v, "#workspace-publish")
      assert has_element?(v, "#workspace-review", "Revised region")
      given("crm.archive_custom_field", %{field_id: id, expected_version: 2})
      send(v.pid, :directory_access)
      refute render(v) =~ "Revised region"
      refute has_element?(v, "#workspace-confirm")
      assert has_element?(v, column(id), "Unavailable field")
      click(v, "#workspace-publish")
      refute has_element?(v, "#workspace-confirm")
      click(v, column(id))
      click(v, "#workspace-publish")
      assert has_element?(v, "#workspace-review", kept)
    end

    test "#{kind} shared table resolves the label without storing it or copying a private column",
         %{conn: conn} do
      kind = unquote(kind)
      path = unquote(path)
      key = String.to_existing_atom(kind <> "_id")
      target = given(unquote(action), if(kind == "person", do: %{}, else: %{name: "North"}), key)
      id = Ecto.UUID.generate()

      given("crm.define_custom_field", %{
        field_id: id,
        key: "region",
        record_kind: kind,
        name: "Sales territory",
        read_scope: "explicit_grants",
        edit_scope: "explicit_grants",
        constraints: "{}",
        field_type: "boolean"
      })

      {:ok, v, _} = live(signed_in(conn), path)
      click(v, "#workspace-menu")
      click(v, "[phx-click='workspace:field']")
      click(v, "#workspace-publish")
      v |> form("#workspace-review") |> render_submit()
      assert has_element?(v, "#workspace-current")
      assert has_element?(v, "th", "Sales territory")
      assert has_element?(v, "td", "Never entered")

      given("crm.set_#{kind}_custom_value", %{
        key => target,
        field_id: id,
        expected_revision: 0,
        expected_lifecycle_revision: 0,
        expected_field_version: 1,
        value_json: ~s|{"type":"boolean","value":false}|
      })

      send(v.pid, :directory_access)
      assert has_element?(v, "td", "false")
      actor = EhosContract.Actor.credential("viewer", member_capabilities())

      [view] =
        CrmWeb.ContractCall.rows(actor, "crm.list_workspace_views", %{
          kind: kind,
          page: 1,
          page_size: 10
        })

      assert view.definition =~ "custom:" <> id
      refute view.definition =~ "Sales territory"
      click(v, "#views-new")
      v |> form("#view-save", name: "Personal") |> render_submit()
      {:ok, saved} = Crm.DirectoryViews.read("member-tim", String.to_existing_atom(kind))
      refute inspect(saved) =~ id

      {:ok, limited, _} =
        live(signed_in(conn, "limited", without(["crm.find_custom_field"])), path)

      click(limited, "#workspace-menu")
      refute has_element?(limited, "[phx-click='workspace:open']")
      refute render(limited) =~ "Sales territory"
    end
  end

  defp define_column(kind, i) do
    id = Ecto.UUID.generate()
    name = "Region " <> String.pad_leading(to_string(i), 2, "0")

    given("crm.define_custom_field", %{
      field_id: id,
      key: "region_#{i}",
      record_kind: kind,
      name: name,
      read_scope: "explicit_grants",
      edit_scope: "explicit_grants",
      constraints: "{}",
      field_type: "boolean"
    })

    {id, name}
  end

  defp column(id), do: "[phx-click='workspace:field'][phx-value-id='#{id}']"

  defp choice_count(view) do
    render(view)
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("[phx-click='workspace:field']:not([aria-label])")
    |> Enum.count()
  end

  defp review_token(view) do
    render(view)
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#workspace-review input")
    |> LazyHTML.attribute("value")
    |> hd()
  end

  defp dependency(id) do
    actor = EhosContract.Actor.credential("manager", member_capabilities())
    CrmWeb.ContractCall.row(actor, "crm.custom_field_dependencies", %{field_id: id}).status
  end

  defp click(v, selector), do: v |> element(selector) |> render_click()

  test "changing type keeps entered business text and signing out clears the panel", %{conn: conn} do
    signed = signed_in(conn, "manager", @admin ++ @member)
    {:ok, v, _} = live(signed, @path)

    v
    |> form("form[id^=field-editor]",
      field: %{name: "Segment", key: "segment", type: "single_choice"}
    )
    |> render_change()

    assert has_element?(v, "input[value=Segment]")
    assert has_element?(v, "textarea[name='field[choices]']")

    EhosContract.Auth.Testing.sign_out(
      get_session(signed, EhosContract.Auth.Session.session_key())
    )

    click(v, "button[phx-click=filter]")
    refute has_element?(v, "form[id^=field-editor]")
  end
end

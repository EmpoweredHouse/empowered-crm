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
    test "#{kind} shared table resolves the label without storing it or copying a private column",
         %{conn: conn} do
      kind = unquote(kind)
      path = unquote(path)
      given(unquote(action), if(kind == "person", do: %{}, else: %{name: "North"}))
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
      assert has_element?(v, "td", "Unavailable")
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

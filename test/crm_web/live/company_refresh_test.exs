defmodule CrmWeb.CompanyRefreshTest do
  use CrmWeb.LiveCase

  @marker "Pending search"

  test "an off-page rename and domain edit preserving order keep page two and the draft", %{
    conn: conn
  } do
    {view, id} = open(signed_in(conn))
    draft = edit(view)

    given_as("member-ann", "crm.edit_company", %{
      company_id: id,
      name: "Acme 01 renamed",
      domain_name: %{primary_link_url: "example.test"},
      annual_revenue: money(1)
    })

    refresh(view, draft, 2)
    view |> element("#directory-editor [phx-click='directory:cancel']") |> render_click()
    refute has_element?(view, "#directory-editor")
    assert state(view).controls.filter == nil
  end

  test "a rename moving a row past the page boundary restarts without applying the draft", %{
    conn: conn
  } do
    {view, id} = open(signed_in(conn))
    draft = edit(view)

    given_as("member-ann", "crm.edit_company", %{
      company_id: id,
      name: "Zulu",
      annual_revenue: money(1)
    })

    refresh(view, draft, 1)
    assert hd(state(view).rows).name == "Acme 02"
  end

  test "off-page revenue refreshes the footer and keeps the editor through the page one patch", %{
    conn: conn
  } do
    {view, id} = open(signed_in(conn))
    draft = edit(view)

    given_as("member-ann", "crm.edit_company", %{
      company_id: id,
      name: "Acme 01",
      annual_revenue: money(10)
    })

    refresh(view, draft, 1)
    assert hd(state(view).directory_totals).revenue_by_currency == [money(387)]
    view |> form("#directory-editor") |> render_submit()
    refute has_element?(view, "#directory-editor")
    assert state(view).controls.filter == draft
    assert state(view).rows == []
  end

  test "an ABV table retains the draft on a timer tick and a membership change", %{conn: conn} do
    f = Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("seller"))
    {view, _} = open(signed_in(conn), f.expected["metric_id"])
    draft = edit(view)
    assert state(view).booking_cut
    refresh(view, draft, 2)
    given_as("member-ann", "crm.add_company", %{name: "New company"})
    refresh(view, draft, 1)
    assert hd(state(view).abv_totals).company_count == 29
  end

  test "domain sorting detects a move even when the name stays the same", %{conn: conn} do
    {view, _} = open(signed_in(conn))
    view |> form("#directory-sort", sort: "domain", dir: "desc") |> render_change()
    view |> element("[phx-click='directory:next']") |> render_click()
    draft = edit(view)
    row = hd(state(view).rows)

    given_as("member-ann", "crm.edit_company", %{
      company_id: row.company_id,
      name: row.name,
      annual_revenue: row.annual_revenue,
      domain_name: %{primary_link_url: "example.test"}
    })

    refresh(view, draft, 1)
    assert hd(state(view).rows).company_id == row.company_id
  end

  test "a renewed grant keeps permitted rules and discards a draft referencing a revoked field",
       %{conn: conn} do
    signed = signed_in(conn)
    {view, _} = open(signed)
    draft = edit(view)
    renew(signed, without(["crm.company_directory_totals"]))
    refresh(view, draft, 1)
    assert state(view).directory_totals == []

    view |> element("#directory-fields") |> render_click()

    for key <- state(view).controls.columns, key in ~w(icp employee_count industry_id) do
      view |> element("#column-#{key}") |> render_click()
    end

    edit(view)
    view |> element("[phx-click='directory:rule']") |> render_click()
    [_, rule] = state(view).draft.children

    view
    |> form("#directory-editor", filter: %{rule.id => %{field: "employee_count"}})
    |> render_change()

    view |> form("#directory-editor", filter: %{rule.id => %{value: "98765"}}) |> render_change()
    assert has_element?(view, "input[value='98765']")

    renew(
      signed,
      ~w(crm.page_companies crm.list_companies crm.find_company crm.company_directory_totals)
    )

    send(view.pid, :directory_access)
    refute has_element?(view, "#directory-editor")
    refute has_element?(view, "input[value='98765']")
    assert state(view).draft == nil
    assert hd(state(view).directory_totals).company_count == 27
  end

  defp money(n), do: %{currency_code: "EUR", amount_micros: n}

  defp open(conn, metric \\ nil) do
    ids =
      for n <- 1..27 do
        name = "Acme " <> String.pad_leading("#{n}", 2, "0")
        given("crm.add_company", %{name: name, annual_revenue: money(n)}, :company_id)
      end

    {:ok, view, _} = live(conn, "/companies")

    unless "revenue" in state(view).controls.columns do
      view |> element("#directory-fields") |> render_click()
      view |> element("#column-revenue") |> render_click()
    end

    if metric do
      for selector <- [
            "#workspace-menu",
            "[phx-click='workspace:field'][phx-value-id='metric:#{metric}']",
            "#workspace-publish"
          ] do
        view |> element(selector) |> render_click()
      end

      view |> form("#workspace-review") |> render_submit()
    end

    view |> element("[phx-click='directory:next']") |> render_click()
    assert state(view).controls.page == 2
    {view, hd(ids)}
  end

  defp edit(view) do
    view |> element("#directory-filter") |> render_click()
    %{id: group, children: [rule]} = state(view).draft

    view
    |> form("#directory-editor")
    |> render_change(%{
      "filter" => %{
        group => %{"join" => "or"},
        rule.id => %{"field" => "name", "op" => "contains", "value" => @marker, "currency" => ""}
      }
    })

    assert %{join: "or", children: [%{value: @marker}]} = draft = state(view).draft
    draft
  end

  defp refresh(view, draft, page) do
    send(view.pid, :directory_access)
    assert has_element?(view, "nav[aria-label='Directory pages']", "Page #{page} ·")
    assert has_element?(view, "#directory-editor input[value='#{@marker}']")
    assert state(view).draft == draft
    assert state(view).controls.filter == nil
  end

  defp state(view), do: :sys.get_state(view.pid).socket.assigns

  defp renew(conn, caps) do
    alias EhosContract.Auth.{Session, SignIn, Testing}
    alias SignIn.Sessions
    {:ok, session} = Sessions.fetch(SignIn, Plug.Conn.get_session(conn, Session.session_key()))
    [resource] = Map.keys(session.credentials)
    {:taken, _} = Sessions.take_lease(session, "dir", 5000)

    :ok =
      Sessions.renewed(SignIn, session, "dir", %{
        refresh_token: session.refresh_token,
        id_token: session.id_token,
        resource: resource,
        token: Testing.credential("member-tim", caps),
        expires_at: DateTime.add(DateTime.utc_now(), 600)
      })
  end
end

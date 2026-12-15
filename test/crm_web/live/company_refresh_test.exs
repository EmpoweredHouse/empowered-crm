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

  for page <- [1, 2] do
    @page page
    test "first preview and neighbor survive a changed booking cut on page #{@page}", %{
      conn: conn
    } do
      member = signed_in(conn)
      f = Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("seller"))
      {view, _} = open(member, f.expected["metric_id"])
      if @page == 1, do: view |> element("[phx-click='directory:previous']") |> render_click()
      [first, second | _] = state(view).rows
      change_currency()
      view |> element("#open-company-#{first.company_id}") |> render_click()
      assert has_element?(view, "#company-preview")
      assert state(view).controls.page == @page
      send(view.pid, :directory_access)
      view |> element("#directory-next") |> render_click()
      assert state(view).preview_id == second.company_id
      assert state(view).controls.page == @page
      refute Crm.Bookings.Abv.stale?(state(view).actor, state(view).booking_cut)
    end

    test "first grouping after an ABV change on page #{@page} starts a fresh traversal", %{
      conn: conn
    } do
      token = CrmWeb.ApiCase.member("seller")
      f = Crm.DeclarationFixtures.requests("find_company_abv", token)
      {view, _} = open(signed_in(conn), f.expected["metric_id"])
      if @page == 1, do: view |> element("[phx-click='directory:previous']") |> render_click()
      view |> element("#company-select-page") |> render_click()
      old = state(view)
      assert MapSet.size(old.selection.selected) > 0

      if @page == 1 do
        given(
          "crm.confirm_booking",
          Crm.DeclarationFixtures.requests("confirm_booking", token).success
        )
      else
        change_currency()
      end

      assert Crm.Bookings.Abv.stale?(old.actor, old.booking_cut)
      view |> form("#company-group", dimension: "owner") |> render_change()
      assert has_element?(view, "#company-group option[value=owner][selected]")
      assert has_element?(view, "#companies th", "Account owner")
      a = state(view)
      assert a.controls.page == 1
      assert a.controls.traversal == nil
      assert a.selection.selected == MapSet.new()
      assert a.selection.generation != old.selection.generation
      refute Crm.Bookings.Abv.stale?(a.actor, a.booking_cut)
      {:ok, %{"view" => ref}} = a.request
      assert_patch(view, "/companies?view=" <> ref)

      assert CrmWeb.Directory.resolve(a.session, a.actor, :company, %{"view" => ref}) ==
               {:ok, a.controls}

      send(view.pid, :directory_access)
      assert has_element?(view, "#companies th", "Account owner")
    end
  end

  test "a revoked directory grant clears the stale table and grouping menu together", %{
    conn: conn
  } do
    signed = signed_in(conn)
    f = Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("seller"))
    {view, _} = open(signed, f.expected["metric_id"])
    view |> element("#company-select-page") |> render_click()
    change_currency()
    renew(signed, without(["crm.page_companies"]))
    view |> form("#company-group", dimension: "owner") |> render_change()
    refute has_element?(view, "#company-group")
    refute has_element?(view, "#companies")
    assert state(view).selection == nil
  end

  for page <- [1, 2], action <- [:edit, :apply, :cancel] do
    @page page
    @action action
    test "first #{@action} survives stale ABV on page #{@page}", %{conn: conn} do
      f = Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("seller"))
      {view, _} = open(signed_in(conn), f.expected["metric_id"])
      if @page == 1, do: view |> element("[phx-click='directory:previous']") |> render_click()
      %{children: [rule]} = edit(view)

      change_currency()

      assert Crm.Bookings.Abv.stale?(state(view).actor, state(view).booking_cut)
      params = %{"filter" => %{rule.id => %{"value" => "Acme 02"}}}
      first_event(view, @action, params)
      assert state(view).controls.page == 1
      refute state(view).paused
    end
  end

  defp first_event(view, :edit, params) do
    view |> form("#directory-editor") |> render_change(params)
    assert has_element?(view, "#directory-editor input[value='Acme 02']")
    assert state(view).controls.filter == nil
  end

  defp first_event(view, :apply, params) do
    view |> form("#directory-editor") |> render_submit(params)
    refute has_element?(view, "#directory-editor")
    assert [%{name: "Acme 02"}] = state(view).rows
  end

  defp first_event(view, :cancel, _) do
    view |> element("#directory-editor [phx-click='directory:cancel']") |> render_click()
    refute has_element?(view, "#directory-editor")
    assert state(view).controls.filter == nil
  end

  test "page selection leaves all matches intact and clears when the page changes", %{conn: conn} do
    {view, _} = open(signed_in(conn))
    view |> element("#company-select-page") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 2 of 2 on this page")
    assert has_element?(view, "#company-footer", "27 companies")
    view |> element("[phx-click='directory:previous']") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 0 of 25 on this page")
  end

  test "group counts include off-page rows even when just one row is checked", %{conn: conn} do
    {view, id} = open(signed_in(conn))
    view |> form("#company-group", dimension: "owner") |> render_change()
    assert state(view).controls.page == 1
    view |> element("#select-#{id}") |> render_click()
    assert has_element?(view, "#companies th", "25 on this page")
    assert has_element?(view, "#companies th", "27 companies")
    view |> element("[phx-click='directory:next']") |> render_click()
    assert has_element?(view, "#companies th", "2 on this page")
    assert has_element?(view, "#companies th", "27 companies")
    assert has_element?(view, "#company-selection", "Selected 0 of 2")

    render_click(view, "company-select", %{
      "generation" => state(view).selection.generation,
      "id" => id
    })

    assert state(view).selection.selected == MapSet.new()
  end

  test "missing FX withholds the full sum and a corrected order refreshes the known subtotal", %{
    conn: conn
  } do
    token = CrmWeb.ApiCase.member("seller")
    f = Crm.DeclarationFixtures.requests("find_company_abv", token)
    p = Crm.DeclarationFixtures.requests("confirm_booking", token).success
    line = hd(Jason.decode!(p.lines_json)["lines"])

    usd = %{
      p
      | lines_json: Jason.encode!(%{format: 1, lines: [%{line | "currency_code" => "USD"}]})
    }

    given("crm.confirm_booking", usd)
    signed = signed_in(conn)
    {view, _} = open(signed, f.expected["metric_id"])
    assert has_element?(view, "#company-footer", "Full total withheld")
    assert has_element?(view, "#company-footer", "Known subtotal 160,000.00 PLN")
    assert has_element?(view, "#company-footer", "80,000.00 USD")
    assert has_element?(view, "#company-footer", "1 incomplete")
    assert has_element?(view, "#company-footer", "ECB rate unavailable")

    given(
      "crm.correct_booking",
      Map.merge(p, %{
        expected_revision: 1,
        expected_prior_company_version: 1,
        expected_prior_opportunity_version: 1,
        reason: "terms"
      })
    )

    send(view.pid, :directory_access)
    assert has_element?(view, "#company-footer", "Known subtotal 240,000.00 PLN")
    refute has_element?(view, "#company-footer", "USD")
    renew(signed, without(["crm.company_directory_totals"]))
    send(view.pid, :directory_access)
    refute has_element?(view, "#company-footer", "Annual revenue")
    assert has_element?(view, "#company-footer", "Confirmed-order ABV")
    renew(signed, without(["crm.company_abv_totals"]))
    send(view.pid, :directory_access)
    assert has_element?(view, "#company-footer", "Annual revenue")
    refute has_element?(view, "#company-footer", "Confirmed-order ABV")
  end

  test "a stale invalid Apply keeps the submitted draft correctable after the restart", %{
    conn: conn
  } do
    f = Crm.DeclarationFixtures.requests("find_company_abv", CrmWeb.ApiCase.member("seller"))
    {view, _} = open(signed_in(conn), f.expected["metric_id"])
    %{children: [rule]} = edit(view)

    view
    |> form("#directory-editor", filter: %{rule.id => %{field: "employee_count"}})
    |> render_change()

    change_currency()

    view |> form("#directory-editor", filter: %{rule.id => %{value: "-9"}}) |> render_submit()
    assert state(view).controls.page == 1
    assert state(view).controls.filter == nil
    assert has_element?(view, "#directory-editor [role=alert]")
    assert has_element?(view, "#directory-editor input[value='-9']")
    view |> form("#directory-editor", filter: %{rule.id => %{value: "9"}}) |> render_submit()
    refute has_element?(view, "#directory-editor")
    assert state(view).controls.filter
  end

  test "a renewed grant invalidates selected IDs even when the visible rows do not change", %{
    conn: conn
  } do
    signed = signed_in(conn)
    {view, _} = open(signed)
    view |> element("[phx-click='directory:previous']") |> render_click()
    view |> element("#company-select-page") |> render_click()
    assert has_element?(view, "#company-selection", "Selected 25 of 25")
    renew(signed, without(["crm.find_company_main_contact"]))
    send(view.pid, :directory_access)
    assert has_element?(view, "#company-selection", "Selected 0 of 25")
    refute has_element?(view, "th", "Main contact")
  end

  defp change_currency do
    given("crm.set_reporting_currency", %{
      reporting_id: "organization",
      expected_revision: 1,
      currency_code: "EUR"
    })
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

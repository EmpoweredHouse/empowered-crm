defmodule CrmWeb.NavigationLiveTest do
  use CrmWeb.LiveCase

  test "each workspace link opens its destination and marks only that section", %{conn: conn} do
    conn = signed_in(conn)
    {:ok, view, _} = live(conn, ~p"/companies")

    destinations = [
      companies: ~p"/companies",
      people: ~p"/people",
      opportunities: ~p"/opportunities",
      tasks: ~p"/tasks",
      notes: ~p"/notes",
      dashboards: ~p"/dashboards",
      workflows: ~p"/workflows",
      campaigns: ~p"/campaigns",
      settings: ~p"/settings/accounts"
    ]

    Enum.reduce(destinations, view, fn {key, path}, current ->
      {:ok, page, _} =
        current |> element("#nav-#{key}") |> render_click() |> follow_redirect(conn, path)

      assert_active(page, key)
      page
    end)
  end

  test "the board and record pages keep their parent section active", %{conn: conn} do
    conn = signed_in(conn)

    for {section, id} <- [
          companies: given("crm.add_company", %{name: "North"}, :company_id),
          people: given("crm.add_person", %{name: %{first_name: "Tim"}}, :person_id),
          opportunities: given("crm.create_opportunity", %{name: "Renewal"}, :opportunity_id),
          opportunities: "board",
          tasks: given("crm.create_task", %{title: "Call"}, :task_id),
          notes: given("crm.create_note", %{title: "Minutes"}, :note_id),
          dashboards: given("crm.create_dashboard", %{title: "Pipeline"}, :dashboard_id),
          workflows: given("crm.create_workflow", %{name: "Follow up"}, :workflow_id),
          campaigns: given("crm.create_campaign", %{name: "Launch"}, :campaign_id)
        ] do
      {:ok, page, _} = live(conn, "/#{section}/#{id}")
      assert_active(page, section)
    end
  end

  test "a missing list grant removes the destination without taking away create", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn, "creator", ["crm.add_company"]), ~p"/companies")
    assert has_element?(view, "#add-company")
    refute has_element?(view, "#crm-nav a[id^=nav-]")
    assert has_element?(view, ~s(#crm-nav #home[href="/"]))
    assert has_element?(view, "#crm-nav [data-phx-theme=system]")
  end

  test "a reader cannot open a create form through a direct toggle", %{conn: conn} do
    for {path, section, kind} <- [
          {~p"/companies", "companies", "company"},
          {~p"/people", "people", "person"},
          {~p"/opportunities", "opportunities", "opportunity"},
          {~p"/opportunities/board", "opportunities", "opportunity"},
          {~p"/tasks", "tasks", "task"}
        ] do
      grants =
        if section == "tasks",
          do: ~w(crm.page_tasks crm.list_tasks crm.find_task),
          else: ["crm.list_#{section}"]

      {:ok, view, _} = live(signed_in(conn, "reader", grants), path)
      assert has_element?(view, "#nav-#{section}")
      refute has_element?(view, "#add-#{kind}")
      render_hook(view, "toggle_add", %{})
      refute has_element?(view, "##{kind}-form")
    end
  end

  test "task navigation requires each page grant while creation stays independent", %{conn: conn} do
    grants = ~w(crm.page_tasks crm.list_tasks crm.find_task)

    for missing <- grants do
      {:ok, view, _} =
        live(signed_in(conn, "creator", ["crm.create_task" | grants -- [missing]]), "/tasks")

      refute has_element?(view, "#nav-tasks")
      assert has_element?(view, "#tasks-error")
      assert has_element?(view, "#add-task")
    end
  end

  test "other list readers see their section without a create action", %{conn: conn} do
    for {section, button} <- [
          notes: "add-note",
          dashboards: "add-dashboard",
          workflows: "workflow-add",
          campaigns: "campaign-add"
        ] do
      {:ok, view, _} = live(signed_in(conn, "reader", ["crm.list_#{section}"]), "/#{section}")
      assert has_element?(view, "#nav-#{section}")
      refute has_element?(view, "##{button}")
    end
  end

  test "either personal read permission gives access to settings", %{conn: conn} do
    for grant <- ["crm.connected_accounts_of_member", "crm.blocklist_of_member"] do
      conn = signed_in(conn, "reader", [grant])
      {:ok, view, _} = live(conn, ~p"/companies")

      {:ok, settings, _} =
        view
        |> element("#nav-settings")
        |> render_click()
        |> follow_redirect(conn, ~p"/settings/accounts")

      assert_active(settings, :settings)
      refute has_element?(settings, "#nav-companies")
    end
  end

  test "favorites rely on record access independently of list access", %{conn: conn} do
    id = given("crm.add_company", %{name: "North"}, :company_id)
    Crm.Favorites.add("reader", "company", id)
    reader = signed_in(conn, "reader", ["crm.find_company"])
    {:ok, view, _} = live(reader, ~p"/people")
    refute has_element?(view, "#nav-companies")

    {:ok, _, _} =
      view
      |> element("#favorites a", "North")
      |> render_click()
      |> follow_redirect(reader, ~p"/companies/#{id}")

    {:ok, denied, _} = live(signed_in(conn, "reader", ["crm.list_companies"]), ~p"/people")
    refute has_element?(denied, "#favorites")
  end

  test "narrow navigation has an opener and a close button", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), ~p"/companies")
    assert has_element?(view, ~s(#nav-open[aria-controls="crm-nav"][aria-expanded="false"]))
    assert has_element?(view, "#crm-nav #nav-close")
  end

  defp assert_active(view, key) do
    assert has_element?(view, ~s(#crm-nav #nav-#{key}[aria-current="page"]))
    refute has_element?(view, ~s|#crm-nav a[aria-current]:not(#nav-#{key})|)
  end
end

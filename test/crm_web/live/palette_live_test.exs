defmodule CrmWeb.PaletteLiveTest do
  use CrmWeb.LiveCase

  test "a new board opportunity starts blank after correcting a refused draft", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), "/opportunities/board")
    render_hook(view, "palette:open", %{"revision" => 1})
    view |> element("#palette-create-opportunities") |> render_click()
    draft = %{name: "Renewal", amount: "10", currency: "US"}
    view |> form("#opportunity-form", opportunity: draft) |> render_submit()
    assert has_element?(view, "#opportunity-form input[value=Renewal]")
    render_hook(view, "palette:open", %{"revision" => 2})
    view |> element("#palette-create-opportunities") |> render_click()
    assert has_element?(view, "#opportunity-form input[value=Renewal]")

    view |> form("#opportunity-form", opportunity: %{draft | currency: "USD"}) |> render_submit()
    refute has_element?(view, "#opportunity-form")
    render_hook(view, "palette:open", %{"revision" => 3})
    view |> element("#palette-create-opportunities") |> render_click()
    assert has_element?(view, "#opportunity-form #opportunity_name[value='']")
    assert has_element?(view, "#opportunity-form #opportunity_currency[value='']")
  end

  test "search opens the authorized record without copying the term to its URL", %{conn: conn} do
    id = given("crm.create_task", %{title: "Pilot renewal"}, :task_id)
    {:ok, view, _} = live(signed_in(conn), "/companies?q=pilot")
    render_hook(view, "palette:open", %{"revision" => 1})
    render_hook(view, "palette:input", %{"term" => "renewal"})
    render_async(view, 2000)
    view |> element("#search-options [data-kind=task]", "Pilot renewal") |> render_click()
    assert_redirect(view, "/tasks/#{id}")
  end

  test "creation grants are independent of visible lists and never execute commands", %{
    conn: conn
  } do
    {:ok, view, _} =
      live(
        signed_in(conn, "creator", [
          "crm.add_company",
          "crm.page_tasks",
          "crm.list_tasks",
          "crm.find_task"
        ]),
        "/tasks"
      )

    render_hook(view, "palette:open", %{"revision" => 1})
    assert has_element?(view, "#palette-go-tasks")
    assert has_element?(view, "#search-options", "New company")
    refute has_element?(view, "#search-options", "Companies")
    refute has_element?(view, "#search-options", "New task")
    view |> element("#search-options [data-create=companies]") |> render_click()
    assert_redirect(view, "/companies?create=1")
  end

  test "only the six form actions open and a forged create flag grants nothing", %{conn: conn} do
    for {section, name} <- [
          companies: "company",
          people: "person",
          tasks: "task",
          opportunities: "opportunity",
          campaigns: "campaign",
          workflows: "workflow"
        ] do
      {:ok, view, _} = live(signed_in(conn), "/settings/accounts")
      render_hook(view, "palette:open", %{"revision" => 1})
      refute has_element?(view, "#palette-create-notes")
      refute has_element?(view, "#palette-create-dashboards")
      assert has_element?(view, "#palette-go-notes")
      assert has_element?(view, "#palette-go-dashboards")
      view |> element("#palette-create-#{section}") |> render_click()
      path = "/#{section}?create=1"
      assert_redirect(view, path)
      {:ok, page, _} = live(signed_in(conn), path)
      assert has_element?(page, "##{name}-form")
      {:ok, denied, _} = live(signed_in(conn, "reader", []), path)
      refute has_element?(denied, "##{name}-form")
    end
  end

  test "a superseded or closed search cannot leave an actionable hit", %{conn: conn} do
    given("crm.create_task", %{title: "Earlier"})
    {:ok, view, _} = live(signed_in(conn), "/workflows")
    render_hook(view, "palette:open", %{"revision" => 1})
    render_hook(view, "palette:input", %{"term" => "Earlier"})
    render_hook(view, "palette:input", %{"term" => "Later"})
    assert has_element?(view, "#palette-results", "Searching")
    render_async(view, 2000)
    assert has_element?(view, "#palette-results", "No matches")
    render_hook(view, "palette:input", %{"term" => "Earlier"})
    render_hook(view, "palette:close", %{})
    render_async(view, 2000)
    render_hook(view, "palette:input", %{"term" => "Earlier"})
    render_async(view, 2000)
    refute has_element?(view, "#palette-results[data-revision]")
    refute has_element?(view, "#search-options [role=option]")
  end

  test "malformed terms, foreign selections and submitted routes are inert", %{conn: conn} do
    id = given("crm.create_task", %{title: "Renewal"}, :task_id)
    {:ok, view, _} = live(signed_in(conn), "/workflows")
    render_hook(view, "palette:open", %{"revision" => 1})

    for term <- [String.duplicate("é", 65), ["a"], %{"term" => "a"}] do
      render_hook(view, "palette:input", %{"term" => term})
      assert has_element?(view, "#palette-results", "128 bytes")
      refute has_element?(view, "#search-options [role=option]")
    end

    render_hook(view, "palette:input", %{"term" => "Renewal"})
    render_async(view, 2000)

    for params <- [
          %{"path" => "/tasks"},
          %{"create" => "notes"},
          %{"kind" => "task", "id" => []},
          %{"kind" => "company", "id" => id},
          %{"kind" => "task", "id" => "unseen"}
        ] do
      render_hook(view, "palette:select", params)
      assert has_element?(view, "#palette-results", "no longer available")
    end
  end

  test "a denied group disappears and another group retries without losing a sibling", %{
    conn: conn
  } do
    given("crm.create_task", %{title: "Renewal"})
    given("crm.add_company", %{name: "Renewal"})
    given("crm.create_opportunity", %{name: "Renewal"})

    {:ok, view, _} =
      live(signed_in(conn, "member-tim", without(["crm.find_company"])), "/workflows")

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn
      _, "crm.search_tasks", _ -> {:error, :not_caught_up}
      actor, name, params -> CrmWeb.RecordQueryImpl.read(actor, name, params)
    end)

    render_hook(view, "palette:open", %{"revision" => 1})
    render_hook(view, "palette:input", %{"term" => "Renewal"})
    render_async(view, 2000)
    refute has_element?(view, "#search-options", "Companies")
    assert has_element?(view, "#palette-hit-opportunity-0")

    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn actor, "crm.search_tasks" = name, params ->
      CrmWeb.RecordQueryImpl.read(actor, name, params)
    end)

    view |> element("#palette-retry-task") |> render_click()
    assert has_element?(view, "#palette-hit-task-0")
    assert has_element?(view, "#palette-hit-opportunity-0")
  end

  test "a failed renewal during activation clears everything until a fresh retry", %{conn: conn} do
    given("crm.add_company", %{name: "Renewal"})
    given("crm.create_task", %{title: "Renewal"})
    {:ok, view, _} = live(signed_in(conn), "/workflows")
    render_hook(view, "palette:open", %{"revision" => 1})
    render_hook(view, "palette:input", %{"term" => "Renewal"})
    render_async(view, 2000)

    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn _, "crm.search_tasks", _ ->
      {:error, :renewal_busy}
    end)

    view |> element("#palette-hit-task-0") |> render_click()
    refute has_element?(view, "#palette-results", "Renewal")
    assert has_element?(view, "#palette-results", "temporarily unavailable")
    Hammox.stub_with(CrmWeb.RecordQueryMock, CrmWeb.RecordQueryImpl)
    view |> element("#palette-retry") |> render_click()
    render_async(view, 2000)
    assert has_element?(view, "#palette-hit-company-0")
    assert has_element?(view, "#palette-hit-task-0")

    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn _, "crm.search_tasks", _ ->
      {:error, :missing_capability}
    end)

    view |> element("#palette-hit-task-0") |> render_click()
    refute has_element?(view, "#palette-results", "Tasks")
    assert has_element?(view, "#palette-hit-company-0")
  end

  test "sign-out removes hits and fixed choices before activation", %{conn: conn} do
    conn = signed_in(conn)
    given("crm.create_task", %{title: "Renewal"})
    {:ok, view, _} = live(conn, "/workflows")
    render_hook(view, "palette:open", %{"revision" => 1})
    render_hook(view, "palette:input", %{"term" => "Renewal"})
    render_async(view, 2000)

    :ok =
      EhosContract.Auth.Testing.sign_out(
        get_session(conn, EhosContract.Auth.Session.session_key())
      )

    view |> element("#palette-hit-task-0") |> render_click()
    assert has_element?(view, "#palette-results", "Session ended")
    refute has_element?(view, "#search-options [role=option]")
    render_hook(view, "palette:open", %{"revision" => 2})
    refute has_element?(view, "#search-options [role=option]")
  end

  test "LiveView event logs filter the term even for rejected input", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), "/workflows")
    render_hook(view, "palette:open", %{"revision" => 1})
    marker = Base.url_encode64(:crypto.strong_rand_bytes(16))
    previous = Logger.get_module_level(Phoenix.LiveView.Logger)

    on_exit(fn ->
      Logger.delete_module_level(Phoenix.LiveView.Logger)
      for {mod, level} <- previous, do: Logger.put_module_level(mod, level)
    end)

    Logger.put_module_level(Phoenix.LiveView.Logger, :debug)

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        render_hook(view, "palette:input", %{"term" => marker})
        render_async(view, 2000)
        render_hook(view, "palette:input", %{"term" => String.duplicate(marker, 10)})
      end)

    assert log =~ "palette:input"
    refute String.contains?(log, marker)
  end
end

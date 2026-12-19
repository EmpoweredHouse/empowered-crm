defmodule CrmWeb.TaskPreviewTest do
  use CrmWeb.LiveCase

  test "an independent preview keeps filters, resolves typed links and never adds page moves", %{
    conn: conn
  } do
    company = given("crm.add_company", %{name: "Harbor"}, :company_id)
    person = given("crm.add_person", %{name: %{first_name: "Mira"}}, :person_id)

    deal =
      given("crm.create_opportunity", %{name: "Renewal", company_id: company}, :opportunity_id)

    id =
      given(
        "crm.create_task",
        %{
          title: "Confirm",
          assignee_id: "member-tim",
          body: %{markdown: "**Terms**"},
          due_at: "2026-12-19T00:00:00Z",
          due_kind: :calendar_day
        },
        :task_id
      )

    for link <- [%{company_id: company}, %{person_id: person}, %{opportunity_id: deal}],
        do: given("crm.link_task", Map.put(link, :task_id, id))

    given("crm.create_task", %{title: "Other"})
    assert %{failing: []} = EhosContract.Testing.drain()

    {:ok, view, _} =
      live(signed_in(conn), "/tasks?layout=board&q=Other&page_size=1&preview=#{id}")

    assert has_element?(view, "#task-preview", "member-tim")
    assert has_element?(view, "#task-preview", "**Terms**")
    assert has_element?(view, "#task-preview", "2026-12-19")

    for {path, name} <- [
          {"companies/#{company}", "Harbor"},
          {"people/#{person}", "Mira"},
          {"opportunities/#{deal}", "Renewal"}
        ] do
      assert view |> element("#task-preview a[href='/#{path}']") |> render() =~ name
    end

    assert has_element?(view, "#task-preview #timeline li")
    refute has_element?(view, "#timeline a")
    refute has_element?(view, "#complete-#{id}")
    assert has_element?(view, "#tasks-all", "All Tasks 1")
    view |> element("#preview-close") |> render_click()
    assert_patch(view, "/tasks?layout=board&page_size=1&q=Other")
    refute has_element?(view, "#task-preview")
  end

  test "a find grant alone cannot disclose a linked task even outside the search", %{conn: conn} do
    id = given("crm.create_task", %{title: "Private details"}, :task_id)
    given("crm.link_task", %{task_id: id, company_id: "absent-company"})

    for grant <- ~w(crm.page_tasks crm.find_task crm.list_companies) do
      {:ok, view, html} =
        live(signed_in(conn, "reader", without([grant])), "/tasks?q=Other&preview=#{id}")

      refute html =~ "Private details"
      refute has_element?(view, "#preview-open")
      assert has_element?(view, "#tasks-error, #task-preview-error")
    end

    {:ok, view, _} = live(signed_in(conn), "/tasks?q=Other&preview=#{id}")
    assert has_element?(view, "#task-preview", "Private details")
    refute render(view) =~ "absent-company"
    given("crm.delete_task", %{task_id: id})
    render_click(view, "retry")
    assert has_element?(view, "#task-preview-error")
    refute render(view) =~ "Private details"
  end

  test "quick entry keeps an unassigned draft and confirms only an identical retry", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), "/tasks")
    view |> element("#add-task") |> render_click()
    assert has_element?(view, "#task_assignee option[value=me][selected]")

    [key] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#task-form input[type=hidden]")
      |> LazyHTML.attribute("value")

    params = %{"title" => "Call", "assignee" => "unassigned", "submission" => key}

    assert render_submit(view, "add", %{"task" => %{params | "assignee" => "other"}}) =~
             "Choose Me or Unassigned"

    assert render_submit(view, "add", %{"task" => Map.put(params, "due", "bad")}) =~
             "Enter a date"

    assert has_element?(view, "#task_assignee option[value=unassigned][selected]")
    assert has_element?(view, "#task-form input[value='#{key}']")
    assert render_submit(view, "add", %{"task" => params}) =~ "Task created"
    assert render_submit(view, "add", %{"task" => params}) =~ "Earlier creation confirmed"

    assert render_submit(view, "add", %{"task" => %{params | "assignee" => "me"}}) =~
             "Later changes were not saved"

    assert [%{title: "Call", due_at: nil, assignee_id: nil}] =
             CrmWeb.ContractCall.rows(
               EhosContract.Actor.credential("member-tim", member_capabilities()),
               "crm.list_tasks"
             )
  end

  for event <- ["draft", "add"], field <- ["assignee", "title", "due", "submission"] do
    @event event
    @field field
    test "#{event} rejects a nested #{field} and retains the other edits and key", %{conn: conn} do
      {:ok, view, _} = live(signed_in(conn), "/tasks")
      view |> element("#add-task") |> render_click()

      [key] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#task-form input[type=hidden]")
        |> LazyHTML.attribute("value")

      draft = %{
        "title" => "Call",
        "due" => "2027-01-02",
        "assignee" => "unassigned",
        "submission" => key
      }

      render_change(view, "draft", %{"task" => draft})
      edits = %{draft | "title" => "Follow up", "due" => "2027-02-03"}
      params = %{"task" => Map.put(edits, @field, %{"nested" => "invalid"})}

      if @event == "draft",
        do: render_change(view, "draft", params),
        else: render_submit(view, "add", params)

      expected = Map.put(edits, @field, draft[@field])
      assert has_element?(view, "#task_title[value='#{expected["title"]}']")
      assert has_element?(view, "#task_due[value='#{expected["due"]}']")
      assert has_element?(view, "#task_assignee option[value=unassigned][selected]")
      assert has_element?(view, "#task-form input[value='#{key}']")
      assert has_element?(view, "#flash-error")
      actor = EhosContract.Actor.credential("member-tim", member_capabilities())
      assert CrmWeb.ContractCall.rows(actor, "crm.list_tasks") == []
    end
  end

  test "an empty history differs from a refused read and a stale move reloads the panel", %{
    conn: conn
  } do
    id = given("crm.create_task", %{title: "Review"}, :task_id)
    {:ok, view, _} = live(signed_in(conn), "/tasks?preview=#{id}")
    assert has_element?(view, "#timeline-empty")
    assert has_element?(view, "#task-preview", "No linked records")
    assert has_element?(view, "#task-preview", "Unassigned")
    assert view |> element("#moves-#{id}") |> render() =~ "Move"
    given("crm.change_task_status", %{task_id: id, status: :in_progress})
    view |> element("#complete-#{id}") |> render_click()
    assert has_element?(view, "#task-preview", "In progress")

    {:ok, limited, _} =
      live(
        signed_in(conn, "reader", without(~w(crm.timeline crm.change_task_status))),
        "/tasks?preview=#{id}"
      )

    assert has_element?(limited, "#task-preview", "History unavailable")
    refute has_element?(limited, "#timeline-empty, [data-task-actions]")
  end

  test "a blank title remains optional and creation requires a fresh grant", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn), "/tasks")
    view |> element("#add-task") |> render_click()
    view |> form("#task-form", task: %{title: ""}) |> render_submit()
    assert has_element?(view, "#tasks", "Untitled task")
    {:ok, limited, _} = live(signed_in(conn, "reader", without(["crm.create_task"])), "/tasks")
    refute has_element?(limited, "#add-task")
  end

  test "a restricted placeholder supplies no preview authority", %{conn: conn} do
    id = given("crm.create_task", %{title: "Hidden title"}, :task_id)

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn actor, "crm.page_tasks", query ->
      {:ok, page} = CrmWeb.RecordQueryImpl.read(actor, "crm.page_tasks", query)
      {:ok, %{page | items: [], restricted_count: 1, restricted_items: [%{due_at: nil}]}}
    end)

    {:ok, view, html} = live(signed_in(conn), "/tasks?preview=#{id}")
    assert has_element?(view, "#restricted-tasks", "Restricted task")
    refute has_element?(view, "#task-preview, #preview-open, [data-task-actions]")
    refute html =~ "Hidden title"
    refute html =~ id
  end
end

Hammox.defmock(CrmWeb.RestrictedTaskEvidenceMock, for: Crm.Tasks.Eligibility.Evidence)

defmodule CrmWeb.TaskRestrictedCasesTest do
  use CrmWeb.LiveCase
  import Ecto.Query, only: [dynamic: 2]

  alias Crm.Tasks.{Deadline, Eligibility, StatusHistory, TaskPage}
  alias CrmWeb.{ApiCase, ContractCall, RecordQueryMock, RestrictedTaskEvidenceMock}
  alias EhosContract.{Key, Store}

  @friday ~U[2026-12-18 00:00:00Z]
  @saturday ~U[2026-12-18 23:00:00Z]
  @board "/tasks?view=mine&layout=board"

  setup %{conn: conn} do
    company = given("crm.add_company", %{name: "Harbor", account_owner_id: "sara"}, :company_id)
    person = given("crm.add_person", %{name: %{first_name: "Mira"}}, :person_id)

    [renewal, other] =
      for {name, owner} <- [{"Renewal", "eve-owner"}, {"Expansion", "max-owner"}] do
        given(
          "crm.create_opportunity",
          %{name: name, company_id: company, owner_id: owner},
          :opportunity_id
        )
      end

    id =
      given(
        "crm.create_task",
        %{
          title: "Confirm renewal",
          body: %{markdown: "Private terms"},
          assignee_id: "ben",
          due_kind: :calendar_day,
          due_at: @friday,
          status: :in_progress
        },
        :task_id
      )

    for link <- [%{company_id: company}, %{person_id: person}, %{opportunity_id: renewal}] do
      given("crm.link_task", Map.put(link, :task_id, id))
    end

    visible = given("crm.create_task", %{title: "Read agenda", assignee_id: "ben"}, :task_id)

    targets = [
      %{kind: :company, id: company},
      %{kind: :person, id: person},
      %{kind: :opportunity, id: renewal}
    ]

    member = signed_in(conn, "ben")

    %{
      member: member,
      id: id,
      visible: visible,
      targets: targets,
      other: other,
      before: history(id, company, renewal, other)
    }
  end

  test "a denied renewal keeps only its Friday deadline outside the board until access returns",
       c do
    {:ok, view, _} = live(c.member, @board)
    token = completion(view, c.id)
    mock_page(c)
    evidence(c, [true, true, false])
    render_click(view, "retry")

    assert has_element?(view, "#tasks-mine", "My Tasks 2")
    assert has_element?(view, "#tasks-overdue", "Overdue 1")
    assert has_element?(view, "#tasks-all", "All Tasks 1")
    assert has_element?(view, "#tasks-summary", "Restricted 1")
    assert has_element?(view, "#tasks-summary", "No due date 1")
    assert has_element?(view, "#tasks-summary", "Overdue 0")
    assert has_element?(view, "#column-todo #card-#{c.visible}")
    assert has_element?(view, "#heading-in_progress span[title]", "0")
    assert text_of(view, "#restricted-tasks p") == "Restricted task · 2026-12-18"

    refute has_element?(
             view,
             "#task-board #restricted-tasks, #restricted-tasks :is(button,a,[phx-click],[data-task-actions],[data-id])"
           )

    refute_private(view, c)
    refuse(view, token, c)
    restore(view, c, :refresh)
  end

  test "search, status and another viewer cannot count the denied renewal", c do
    evidence(c, [true, true, false])
    access = decision(c, "ben", "restricted")

    assert %{restricted_items: [item], status_in_progress_count: 0, due_overdue_count: 0} =
             page(access, "ben", %{})

    assert item == %Crm.Domain.Values.RestrictedTaskPageItem{
             due_kind: :calendar_day,
             due_at: @friday,
             owner_name: nil
           }

    for filter <- [%{q: "Confirm renewal"}, %{q: "Private terms"}, %{status: :in_progress}] do
      assert %{
               total: 0,
               mine_count: 0,
               overdue_count: 0,
               all_count: 0,
               restricted_count: 0,
               items: [],
               restricted_items: []
             } =
               page(access, "ben", filter)
    end

    evidence(c, [true, true, false], "anna")

    assert %{total: 0, mine_count: 0, all_count: 1, overdue_count: 0, restricted_items: []} =
             page(decision(c, "anna", "restricted"), "anna", %{})
  end

  test "a hidden task leaves neither an overdue count nor a usable completion choice", c do
    {:ok, view, _} = live(c.member, @board)
    token = completion(view, c.id)
    mock_page(c, "hidden")
    evidence(c, [true, true, false])
    render_click(view, "retry")
    assert has_element?(view, "#tasks-mine", "My Tasks 1")
    assert has_element?(view, "#tasks-overdue", "Overdue 0")
    assert has_element?(view, "#tasks-all", "All Tasks 1")
    refute has_element?(view, "#restricted-tasks")
    refute_private(view, c)
    refuse(view, token, c)
  end

  test "incomplete checks clear even previously visible counts and retry verifies every link anew",
       c do
    {:ok, view, _} = live(c.member, @board)
    token = completion(view, c.id)
    mock_page(c)

    for reads <- [[true, true], [true, nil, false], [false, true], :unverifiable] do
      evidence(c, reads)
      render_click(view, "retry")
      assert has_element?(view, "#tasks-error", "Tasks and counts are unavailable")

      refute has_element?(
               view,
               "#tasks-summary, #task-board, #restricted-tasks, [data-task-actions]"
             )

      for tab <- ~w(mine all overdue done unassigned) do
        refute text_of(view, "#tasks-#{tab}") =~ ~r/\d/
      end

      refute render(view) =~ c.visible
      refute_private(view, c)
      refuse(view, token, c)
      restore(view, c, :retry)
    end
  end

  test "the API separately refuses credentials without edit and status grants", c do
    token = credential("ben", without(["crm.edit_task", "crm.change_task_status"]))

    assert ApiCase.command(token, "crm.edit_task", %{task_id: c.id, title: "Changed"}).status ==
             403

    assert ApiCase.command(token, "crm.change_task_status", %{
             task_id: c.id,
             status: "done",
             expected_status_event_id: hd(c.before.task).id
           }).status == 403

    unchanged(c)
  end

  defp evidence(c, reads, subject \\ "ben") do
    targets = c.targets

    Hammox.stub(RestrictedTaskEvidenceMock, :fetch, fn "pilot", ^subject, ^targets ->
      snapshot(reads, subject, targets)
    end)
  end

  defp snapshot(:unverifiable, _, _), do: :unverifiable

  defp snapshot(reads, subject, targets),
    do: %{
      environment: "pilot",
      subject: subject,
      crm: true,
      reads: Map.new(Enum.zip(targets, reads))
    }

  defp decision(c, subject, denied) do
    outcome =
      case Eligibility.check({"pilot", RestrictedTaskEvidenceMock}, subject, c.targets) do
        :eligible -> "readable"
        :ineligible -> denied
        :unverifiable -> "unavailable"
      end

    dynamic(
      [t],
      fragment("CASE WHEN ? = ? THEN ?::text ELSE 'readable' END", t.task_id, ^c.id, ^outcome)
    )
  end

  defp page(access, subject, filters) do
    params = %{
      view: :mine,
      sort: :due,
      dir: :asc,
      page: 1,
      page_size: 25,
      q: "",
      status: nil,
      trash: false
    }

    TaskPage.read(Map.merge(params, filters), subject, Deadline.window(@saturday), access)
  end

  defp mock_page(c, denied \\ "restricted") do
    Hammox.stub(RecordQueryMock, :read, fn
      %{subject: "ben"} = actor, "crm.page_tasks", %{view: "mine"} ->
        result = page(decision(c, actor.subject, denied), actor.subject, %{})
        {:ok, decorate(result, actor)}

      actor, name, params ->
        CrmWeb.RecordQueryImpl.read(actor, name, params)
    end)
  end

  defp decorate(nil, _), do: nil
  defp decorate(page, actor), do: %{page | items: StatusHistory.decorate(page.items, actor)}

  defp text_of(view, selector) do
    view
    |> element(selector)
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end

  defp completion(view, id) do
    [token] =
      render(view)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#complete-#{id}")
      |> LazyHTML.attribute("phx-value-submission")

    token
  end

  defp refute_private(view, c) do
    html = render(view)

    for value <-
          [
            c.id,
            "Confirm renewal",
            "Private terms",
            "Harbor",
            "Mira",
            "Renewal",
            "eve-owner",
            "Contact owner"
          ] ++ Enum.map(c.targets, & &1.id) do
      refute html =~ value
    end
  end

  defp refuse(view, token, c) do
    render_click(view, "move_task", %{"submission" => token, "status" => "done"})
    assert has_element?(view, "#flash-error", "This move is unavailable")
    refute has_element?(view, "#flash-info")
    unchanged(c)
  end

  defp restore(view, c, action) do
    targets = c.targets

    Hammox.expect(RestrictedTaskEvidenceMock, :fetch, fn "pilot", "ben", ^targets ->
      snapshot([true, true, true], "ben", targets)
    end)

    case action do
      :retry -> view |> element("#tasks-retry") |> render_click()
      :refresh -> render_click(view, "retry")
    end

    refute has_element?(view, "#tasks-error, #restricted-tasks")
    assert has_element?(view, "#column-in_progress #card-#{c.id}", "Confirm renewal")
    assert has_element?(view, "#card-#{c.id} [data-deadline=overdue]", "2026-12-18")
    assert has_element?(view, "#complete-#{c.id}")
    assert has_element?(view, "#tasks-all", "All Tasks 2")
    assert has_element?(view, "#tasks-overdue", "Overdue 1")
    [%{id: company}, %{id: person}, %{id: renewal}] = targets
    id = c.id

    assert %{
             task_id: ^id,
             status: :in_progress,
             assignee_id: "ben",
             due_at: @friday,
             due_kind: :calendar_day,
             company_ids: [^company],
             person_ids: [^person],
             opportunity_ids: [^renewal]
           } =
             ContractCall.row(c.member, "crm.find_task", %{task_id: id})

    assert ContractCall.rows(c.member, "crm.tasks_of_record", %{record_id: c.other}) == []
    unchanged(c)
  end

  defp unchanged(c) do
    [%{id: company}, _, %{id: renewal}] = c.targets
    assert history(c.id, company, renewal, c.other) == c.before
  end

  defp history(id, company, renewal, other) do
    %{
      task: stream(:task, id),
      company: stream(:company, company),
      deals: Enum.map([renewal, other], &stream(:opportunity, &1)),
      events: Crm.Repo.aggregate(EhosContract.Event, :count)
    }
  end

  defp stream(kind, id), do: Store.read_stream(Crm.Repo, Key.stream(kind, [id]))
end

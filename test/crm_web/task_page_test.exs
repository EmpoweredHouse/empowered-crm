defmodule CrmWeb.TaskPageTest do
  use CrmWeb.LiveCase
  alias CrmWeb.ContractCall
  alias Crm.Tasks.{Deadline, TaskPage}
  import Ecto.Query, only: [dynamic: 2]

  test "an empty page retains all matching counts and a link back", %{conn: conn} do
    given("crm.create_task", %{title: "Follow up", assignee_id: "ben"})
    {:ok, view, _} = live(signed_in(conn, "ben"), "/tasks?mine=true&page=2&page_size=1")
    assert has_element?(view, "#tasks-mine", "My Tasks 1")
    assert has_element?(view, "#tasks-previous")
    refute has_element?(view, "#tasks tbody tr")
  end

  test "literal body search precedes tab and deadline counts" do
    given("crm.create_task", %{body: %{markdown: "ŁÓDŹ_%"}, title: "One", assignee_id: "ben"})
    given("crm.create_task", %{title: "ŁódźXX"})

    assert {:ok,
            %{
              total: 1,
              all_count: 1,
              mine_count: 1,
              due_undated_count: 1,
              items: [%{title: "One"}]
            }} = page(%{q: "łódź_%"})
  end

  test "Ben's overlapping totals include only confirmed restricted assignments" do
    visible = given("crm.create_task", %{title: "Readable", assignee_id: "ben"}, :task_id)
    late = ~U[2025-03-29 12:00:00Z]

    secret =
      given(
        "crm.create_task",
        %{title: "Secret", due_at: late, due_kind: :instant, assignee_id: "ben"},
        :task_id
      )

    decision = restricted(secret)

    for {tab, total} <- [all: 1, mine: 2, unassigned: 0, overdue: 1, done: 0] do
      result = sample(decision, %{view: tab})

      assert {result.mine_count, result.all_count, result.overdue_count, result.done_count,
              result.unassigned_count} == {2, 1, 1, 0, 0}

      assert result.total == total
      assert result.restricted_count == if(tab in [:mine, :overdue], do: 1, else: 0)
      assert result.due_undated_count + result.restricted_count == total
      assert result.status_todo_count + result.restricted_count == total
    end

    assert %{items: [%{task_id: ^visible}], restricted_items: []} = sample(decision)
    result = sample(decision, %{page: 2, sort: :title, dir: :desc})
    assert result.items == []

    assert result.restricted_items == [
             %Crm.Domain.Values.RestrictedTaskPageItem{
               due_at: late,
               due_kind: :instant,
               owner_name: nil
             }
           ]

    model = EhosContract.Model.fetch(Crm.Contracts.Tasks)
    fields = Enum.find(model.read_models, &(&1.name == :task_page)).fields
    values = EhosContract.Codec.values(model.domain)
    wire = EhosContract.Codec.encode(fields, result, values)
    assert {:ok, decoded} = EhosContract.Codec.decode(fields, wire, values)
    assert decoded.restricted_items == result.restricted_items
    encoded = Jason.encode!(wire)
    refute encoded =~ secret
    refute encoded =~ "Secret"
    assert sample(decision, %{q: "Secret"}).total == 0
    assert sample(decision, %{status: :todo}).total == 1
    assert sample(decision, %{view: :overdue}, "other").total == 0
    given("crm.change_task_status", %{task_id: secret, status: :done})

    assert %{mine_count: 2, overdue_count: 0, done_count: 0, restricted_count: 1} =
             sample(decision)

    assert %{mine_count: 2, done_count: 1, restricted_count: 0} =
             sample(dynamic([_], fragment("'readable'")))

    assert %{mine_count: 0, total: 0} = sample(dynamic([_], fragment("'hidden'")))
    assert sample(dynamic([_], fragment("'unavailable'"))) == nil
  end

  test "the restricted section ignores private sort fields and shares the page limit", %{
    conn: conn
  } do
    for {title, at} <- [
          {"A", nil},
          {"B", ~U[2026-03-28 11:00:00Z]},
          {"C", ~U[2026-03-28 10:00:00Z]}
        ] do
      given("crm.create_task", %{title: title, due_at: at, assignee_id: "ben"})
    end

    decision = dynamic([_], fragment("'restricted'"))
    result = sample(decision, %{page_size: 3, sort: :title})

    assert Enum.map(result.restricted_items, & &1.due_at) == [
             ~U[2026-03-28 10:00:00Z],
             ~U[2026-03-28 11:00:00Z],
             nil
           ]

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn _, "crm.page_tasks", _ -> {:ok, result} end)
    {:ok, view, _} = live(signed_in(conn, "ben"), "/tasks?view=mine")
    assert has_element?(view, "#restricted-tasks", "Restricted task")
    refute has_element?(view, "#restricted-tasks :is(a,button,[phx-click],[data-id])")
    refute has_element?(view, "#tasks")
  end

  test "the same Warsaw window classifies both clock changes, exact instants and done" do
    for {day, finish} <- [
          {~U[2026-03-29 00:00:00Z], ~U[2026-03-29 22:00:00Z]},
          {~U[2026-10-25 00:00:00Z], ~U[2026-10-25 23:00:00Z]}
        ] do
      given("crm.create_task", %{title: "Day", due_at: day, due_kind: :calendar_day})
      given("crm.create_task", %{title: "Instant", due_at: finish, due_kind: :instant})
      given("crm.create_task", %{title: "Complete", due_at: day, status: :done})

      given("crm.create_task", %{
        title: "Tomorrow",
        due_at: DateTime.add(day, 1, :day),
        due_kind: :calendar_day
      })

      for at <- [
            DateTime.add(finish, -1, :microsecond),
            finish,
            DateTime.add(finish, 1, :microsecond)
          ] do
        assert {:ok, result} = EhosContract.Clock.at(at, fn -> page(%{}) end)
        window = Deadline.window(result.as_of)
        for task <- result.items, do: assert(task.due_group == Deadline.classify(task, window))
        assert result.due_done_count == result.status_done_count
        assert result.overdue_count == result.due_overdue_count
      end
    end
  end

  test "grouping and equal deadlines remain stable across pages and the trash is separate" do
    ids =
      for _ <- 1..3,
          do:
            given("crm.create_task", %{title: "Same", due_at: ~U[2025-01-01 05:00:00Z]}, :task_id)

    undated = given("crm.create_task", %{title: "Undated"}, :task_id)
    trashed = given("crm.create_task", %{title: "Trash"}, :task_id)
    given("crm.delete_task", %{task_id: trashed})

    for dir <- [:asc, :desc], sort <- [:due, :title, :status, :assignee] do
      pages =
        for n <- 1..4 do
          assert {:ok, %{total: 4, items: [item]}} =
                   page(%{page_size: 1, page: n, dir: dir, sort: sort})

          item.task_id
        end

      assert pages == Enum.sort(ids) ++ [undated]
    end

    assert {:ok, %{total: 1, all_count: 4, items: [%{task_id: ^trashed}]}} =
             page(%{in_trash: true})
  end

  test "denial preserves independent creation and invalid pages disclose no counts", %{conn: conn} do
    {:ok, view, _} = live(signed_in(conn, "ben", ["crm.create_task"]), "/tasks")
    assert has_element?(view, "#tasks-error")
    assert has_element?(view, "#add-task")
    refute has_element?(view, "#tasks-summary")
    refute has_element?(view, "#tasks-empty")
    {:ok, invalid, _} = live(signed_in(conn), "/tasks?page=1001")
    assert has_element?(invalid, "#tasks-error", "Check the filters")
    refute has_element?(invalid, "#tasks-summary")
  end

  test "a failed read clears old results and retry refreshes the same selection", %{conn: conn} do
    id = given("crm.create_task", %{title: "Original", assignee_id: "ben"}, :task_id)
    {:ok, view, _} = live(signed_in(conn, "ben"), "/tasks?view=mine&page_size=1")
    assert has_element?(view, "#task-#{id}")

    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn _,
                                                    "crm.page_tasks",
                                                    %{view: "mine", q: "Ori"} ->
      {:error, :unavailable}
    end)

    view |> form("#tasks-toolbar-search", q: "Ori") |> render_submit()
    assert has_element?(view, "#tasks-error")
    refute has_element?(view, "#task-#{id}")
    refute has_element?(view, "#tasks-summary")
    refute has_element?(view, "#tasks-mine", "My Tasks 1")
    Hammox.expect(CrmWeb.RecordQueryMock, :read, &CrmWeb.RecordQueryImpl.read/3)
    view |> element("#tasks-retry") |> render_click()
    assert has_element?(view, "#task-#{id}")
    assert has_element?(view, "#tasks-mine", "My Tasks 1")

    assert [%{task_id: ^id}] =
             ContractCall.rows(
               EhosContract.Actor.credential("ben", member_capabilities()),
               "crm.list_tasks"
             )
  end

  test "the last reachable page explains the cap without losing the full count", %{conn: conn} do
    {:ok, result} = page(%{page_size: 1, page: 1000})

    Hammox.stub(CrmWeb.RecordQueryMock, :read, fn _, "crm.page_tasks", _ ->
      {:ok,
       %{result | total: 1001, all_count: 1001, due_undated_count: 1001, status_todo_count: 1001}}
    end)

    {:ok, view, _} = live(signed_in(conn), "/tasks?page_size=1&page=1000")
    assert has_element?(view, "#tasks-all", "All Tasks 1001")
    assert has_element?(view, "[role=status]", "larger page size")
    refute has_element?(view, "#tasks-next")
  end

  test "SQL returns finite count categories and only the requested page" do
    for _ <- 1..8, do: given("crm.create_task", %{title: "Bounded"})
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.observe/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    assert {:ok, %{total: 8, items: [_, _]}} = page(%{page: 2, page_size: 2, q: "Bounded"})
    assert_received {^ref, counts, 1}
    assert counts =~ "GROUP BY"
    assert_received {^ref, items, 2}
    assert items =~ "LIMIT"
    assert items =~ "OFFSET"
    refute items =~ "Bounded"
    refute_received {^ref, _, _}
  end

  @spec observe(list(), map(), map(), {pid(), reference()}) :: :ok
  def observe(_, _, %{query: query, result: {:ok, %{num_rows: n}}}, {pid, ref})
      when pid == self() do
    if query =~ ~s(FROM "tasks"), do: send(pid, {ref, query, n})
    :ok
  end

  def observe(_, _, _, _), do: :ok

  defp restricted(id),
    do:
      dynamic(
        [t],
        fragment("CASE WHEN ? = ? THEN 'restricted' ELSE 'readable' END", t.task_id, ^id)
      )

  defp sample(decision, changes \\ %{}, viewer \\ "ben") do
    params =
      Map.merge(
        %{
          view: :mine,
          page: 1,
          page_size: 1,
          sort: :due,
          dir: :asc,
          status: nil,
          q: "",
          trash: false
        },
        changes
      )

    TaskPage.read(params, viewer, Deadline.window(~U[2026-03-29 12:00:00Z]), decision)
  end

  defp page(params),
    do:
      ContractCall.query(
        EhosContract.Actor.credential("ben", member_capabilities()),
        "crm.page_tasks",
        params
      )
end

defmodule CrmWeb.TaskDeadlineTest do
  use CrmWeb.ApiCase

  alias Crm.Tasks.Deadline
  alias Crm.Workflows.Calls

  test "Warsaw days end at the next local midnight, including short and long Sundays" do
    for {label, start, finish, hours} <- [
          {~U[2026-03-29 00:00:00Z], ~U[2026-03-28 23:00:00Z], ~U[2026-03-29 22:00:00Z], 23},
          {~U[2026-10-25 00:00:00Z], ~U[2026-10-24 22:00:00Z], ~U[2026-10-25 23:00:00Z], 25},
          {~U[2026-12-18 00:00:00Z], ~U[2026-12-17 23:00:00Z], ~U[2026-12-18 23:00:00Z], 24}
        ] do
      task = %{due_kind: :calendar_day, due_at: label, status: :todo}
      assert DateTime.compare(Deadline.window(start).tomorrow, finish) == :eq
      assert DateTime.diff(finish, start, :hour) == hours

      assert Deadline.classify(task, Deadline.window(DateTime.add(start, -1, :microsecond))) ==
               :next_seven_days

      assert Deadline.classify(task, Deadline.window(start)) == :today

      assert Deadline.classify(task, Deadline.window(DateTime.add(finish, -1, :microsecond))) ==
               :today

      assert Deadline.classify(task, Deadline.window(finish)) == :overdue
      assert Deadline.classify(%{task | status: :done}, Deadline.window(finish)) == :done

      assert Deadline.classify(
               %{task | due_kind: :instant, due_at: finish},
               Deadline.window(finish)
             ) == :today
    end
  end

  test "a single snapshot handles equality, undated tasks and the inclusive seventh day" do
    now = ~U[2026-12-18 13:30:00Z]
    window = Deadline.window(now)
    assert Deadline.classify(%{due_at: nil}, window) == :undated
    assert Deadline.classify(%{status: :done, due_at: nil}, window) == :done

    for kind <- [nil, :instant] do
      task = %{due_at: now, due_kind: kind}
      assert Deadline.classify(task, window) == :today

      assert Deadline.classify(task, Deadline.window(DateTime.add(now, 1, :microsecond))) ==
               :overdue

      assert Deadline.classify(%{task | due_at: window.tomorrow}, window) == :next_seven_days

      assert Deadline.classify(
               %{task | due_at: DateTime.add(window.later, -1, :microsecond)},
               window
             ) == :next_seven_days

      assert Deadline.classify(%{task | due_at: window.later}, window) == :later
    end

    for {day, expected} <- [{1, :next_seven_days}, {7, :next_seven_days}, {8, :later}] do
      assert Deadline.classify(
               %{
                 due_at: DateTime.add(~U[2026-12-18 00:00:00Z], day, :day),
                 due_kind: :calendar_day
               },
               window
             ) == expected
    end
  end

  test "a refused, denied or retried deadline never appends an extra event" do
    token = member("member-tim")
    day = %{due_kind: "calendar_day", due_at: "2026-12-18T01:00:00.000+01:00"}
    id = create(token, "crm.create_task", day, "task_id")
    before = count()

    for {name, fields} <- [{"crm.create_task", %{}}, {"crm.edit_task", %{task_id: id}}] do
      for bad <- [
            %{due_kind: "instant"},
            %{due_kind: "calendar_day"},
            %{day | due_at: "2026-12-18T00:00:00.000001Z"},
            %{day | due_at: "2026-12-18T12:00:00Z"}
          ] do
        assert %{"rejected" => "valid_task_deadline"} =
                 json_response(
                   command(token, name, Map.merge(fields, bad), Ecto.UUID.generate()),
                   422
                 )
      end

      assert command(credential("reader", []), name, Map.merge(fields, day), Ecto.UUID.generate()).status ==
               403
    end

    assert count() == before
    key = Ecto.UUID.generate()
    exact = %{task_id: id, due_kind: "instant", due_at: "2026-12-18T14:30:00.123456+01:00"}
    for _ <- 1..2, do: accepted(command(token, "crm.edit_task", exact, key))
    assert count() == before + 1

    assert %{"due_at" => "2026-12-18T13:30:00.123456Z", "due_kind" => "instant"} =
             row(query(token, "crm.find_task", %{task_id: id}))

    accepted(command(token, "crm.edit_task", %{task_id: id, title: "Replacement"}))
    result = row(query(token, "crm.find_task", %{task_id: id}))
    assert is_nil(result["due_at"]) and is_nil(result["due_kind"])
  end

  test "workflows preserve an omitted pair, reject inconsistent values and clear explicitly" do
    for kind <- ["instant", nil, "calendar_day"] do
      at =
        if kind == "calendar_day", do: "2026-12-18T00:00:00Z", else: "2026-12-18T13:30:00.000001Z"

      fields = %{"due_at" => at, "due_kind" => kind}

      assert {:ok, %{"task_id" => id}} =
               Calls.command("crm.create_task", fields, Ecto.UUID.generate())

      edit = %{"task_id" => id, "title" => "Updated"}
      assert {:ok, _} = Calls.command("crm.edit_task", edit, Ecto.UUID.generate())

      assert {:error, "valid_task_deadline"} =
               Calls.command(
                 "crm.edit_task",
                 Map.put(edit, "due_kind", "instant"),
                 Ecto.UUID.generate()
               )

      token = member("member-tim")
      task = row(query(token, "crm.find_task", %{task_id: id}))
      assert {task["due_at"], task["due_kind"]} == {at, kind}

      assert {:ok, _} =
               Calls.command(
                 "crm.edit_task",
                 Map.merge(edit, %{"due_at" => nil, "due_kind" => nil}),
                 Ecto.UUID.generate()
               )

      task = row(query(token, "crm.find_task", %{task_id: id}))
      assert is_nil(task["due_at"]) and is_nil(task["due_kind"])
    end
  end

  test "a running subscription cannot supply a deadline for a missing task row" do
    token = member("member-tim")
    id = create(token, "crm.create_task", %{due_at: "2026-12-18T00:00:00Z"}, "task_id")
    consumer = EhosContract.Implementations.consumer("crm.tasks:read_model:tasks")
    EhosContract.Subscription.register!(Crm.Repo, [consumer])
    assert :ok = Crm.Tasks.TasksTable.reset()
    before = count()
    edit = %{"task_id" => id, "title" => "Updated"}
    assert {:error, "unavailable"} = Calls.command("crm.edit_task", edit, Ecto.UUID.generate())
    assert count() == before
  end

  test "a workflow refuses a partial edit until the task deadline is current" do
    token = member("member-tim")
    day = %{due_kind: "calendar_day", due_at: "2026-12-18T00:00:00Z"}
    id = create(token, "crm.create_task", day, "task_id")
    key = "crm.tasks:read_model:tasks"
    consumer = EhosContract.Implementations.consumer(key)
    EhosContract.Subscription.register!(Crm.Repo, [consumer])
    before = count()
    edit = %{"task_id" => id, "title" => "Updated"}
    submission = Ecto.UUID.generate()

    assert [%{status: "stale"}] =
             EhosContract.Subscription.register!(Crm.Repo, [%{consumer | version: "changed"}])

    assert {:error, "unavailable"} = Calls.command("crm.edit_task", edit, submission)
    assert :ok = EhosContract.Subscription.rebuild(Crm.Repo, key)
    assert {:error, "unavailable"} = Calls.command("crm.edit_task", edit, submission)
    assert count() == before
    assert %{failing: []} = EhosContract.Testing.drain(only: [key])
    assert {:ok, %{"task_id" => ^id}} = Calls.command("crm.edit_task", edit, submission)
    assert count() == before + 1
    task = row(query(token, "crm.find_task", %{task_id: id}))

    assert {task["title"], task["due_at"], task["due_kind"]} ==
             {edit["title"], day.due_at, day.due_kind}
  end

  test "all task lists order mixed deadlines by boundary, breaking ties by id" do
    token = member("member-tim")
    company = create(token, "crm.add_company", %{name: "Studio"}, "company_id")

    [day, early, tie, late, none] =
      for {kind, time} <- [
            {"calendar_day", "00:00:00"},
            {nil, "13:30:00"},
            {"instant", "23:00:00"},
            {"instant", "23:00:01"},
            {nil, nil}
          ] do
        id =
          create(
            token,
            "crm.create_task",
            %{assignee_id: "member-tim", due_kind: kind, due_at: time && "2026-12-18T#{time}Z"},
            "task_id"
          )

        accepted(command(token, "crm.link_task", %{company_id: company, task_id: id}))
        id
      end

    for {name, params} <- [
          {"crm.list_tasks", %{}},
          {"crm.tasks_of_assignee", %{assignee_id: "member-tim"}},
          {"crm.tasks_of_record", %{record_id: company}}
        ] do
      assert Enum.map(rows(query(token, name, params)), & &1["task_id"]) ==
               [early] ++ Enum.sort([day, tie]) ++ [late, none]
    end
  end

  defp count, do: Crm.Repo.aggregate("ehos_contract_events", :count)
end

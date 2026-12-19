defmodule CrmWeb.TaskStatusTest do
  use CrmWeb.ApiCase
  alias Crm.Tasks.{Deadline, StatusHistory}
  alias Crm.Workflows.Calls
  alias EhosContract.{Key, Store}

  @move "crm.change_task_status"
  @friday "2026-12-18T00:00:00Z"

  test "Anna completes Ben's renewal and Ben reopens with the current Friday deadline at Warsaw midnight" do
    anna = member("anna")
    ben = member("ben")
    company = create(anna, "crm.add_company", %{name: "Harbor"}, "company_id")
    person = create(anna, "crm.add_person", %{name: %{first_name: "Mira"}}, "person_id")

    deals =
      for owner <- ["eve", "max"] do
        create(
          anna,
          "crm.create_opportunity",
          %{owner_id: owner, company_id: company},
          "opportunity_id"
        )
      end

    [renewal, other] = deals
    originals = Enum.map(deals, &stream(&1, :opportunity))
    id = create(anna, "crm.create_task", %{assignee_id: "ben", status: "in_progress"}, "task_id")
    [first] = stream(id)

    for link <- [%{company_id: company}, %{person_id: person}, %{opportunity_id: renewal}] do
      accepted(command(anna, "crm.link_task", Map.put(link, :task_id, id)))
    end

    accepted(
      command(anna, @move, %{task_id: id, status: "done", expected_status_event_id: first.id})
    )

    completion = List.last(stream(id))

    accepted(
      command(ben, "crm.edit_task", %{
        task_id: id,
        title: "Renewal",
        due_kind: "calendar_day",
        due_at: @friday
      })
    )

    history = stream(id)
    assert %{actor: "actor:anna"} = completion

    assert %{"mine_count" => 1, "done_count" => 1, "overdue_count" => 0} =
             row(query(ben, "crm.page_tasks", %{view: "mine"}))

    accepted(
      command(ben, @move, %{
        task_id: id,
        status: "in_progress",
        expected_status_event_id: completion.id
      })
    )

    assert stream(id) |> Enum.drop(-1) == history

    assert %{actor: "actor:ben", payload: %{"task_id" => ^id, "status" => "in_progress"}} =
             List.last(stream(id))

    assert %{
             "task_id" => ^id,
             "status" => "in_progress",
             "assignee_id" => "ben",
             "title" => "Renewal",
             "company_ids" => [^company],
             "person_ids" => [^person],
             "opportunity_ids" => [^renewal],
             "due_kind" => "calendar_day",
             "due_at" => @friday
           } = row(query(ben, "crm.find_task", %{task_id: id}))

    assert Enum.map(deals, &stream(&1, :opportunity)) == originals
    assert rows(query(ben, "crm.tasks_of_record", %{record_id: other})) == []
    actor = EhosContract.Actor.credential("ben", CrmWeb.LiveCase.member_capabilities())
    task = CrmWeb.ContractCall.row(actor, "crm.find_task", %{task_id: id})
    assert Deadline.classify(task, Deadline.window(~U[2026-12-18 22:59:59Z])) == :today
    sat = Deadline.window(~U[2026-12-18 23:00:00Z])
    assert Deadline.classify(%{task | status: :done}, sat) == :done
    assert Deadline.classify(task, sat) == :overdue
  end

  test "lifecycle, stale, unchanged and wrong prior status refuse in order without appends" do
    t = member("ben")
    id = create(t, "crm.create_task", %{status: "done"}, "task_id")
    [first] = stream(id)
    move = %{task_id: id, status: "done", expected_status_event_id: first.id}
    assert %{"invalid" => _} = json_response(command(t, @move, %{task_id: id}), 422)
    refuse(t, move, "another_status")
    refuse(t, %{move | status: "in_progress"}, "reopen_to_prior_status")
    accepted(command(t, @move, %{move | status: "todo"}))

    for status <- ["in_progress", "done"] do
      accepted(command(t, @move, %{task_id: id, status: status}))
    end

    refuse(t, move, "current_task_status")
    refuse(t, %{move | status: "in_progress"}, "current_task_status")
    refuse(t, %{task_id: id, status: "todo"}, "reopen_to_prior_status")
    refuse(t, %{task_id: id, status: "done"}, "another_status")
    accepted(command(t, "crm.delete_task", %{task_id: id}))
    refuse(t, move, "only_an_active_task")
  end

  test "workflows may omit the marker but cannot confirm a changed duplicate or stale move" do
    id = create(member("anna"), "crm.create_task", %{status: "in_progress"}, "task_id")
    marker = hd(stream(id)).id
    key = Ecto.UUID.generate()
    input = %{"task_id" => id, "status" => "done", "expected_status_event_id" => marker}
    result = {:ok, %{"task_id" => id}}
    assert Calls.command(@move, input, key) == result
    assert List.last(stream(id)).actor == "system:workflow"

    assert Calls.command(@move, %{"task_id" => id, "status" => "todo"}, Ecto.UUID.generate()) ==
             {:error, "reopen_to_prior_status"}

    assert Calls.command(
             @move,
             %{"task_id" => id, "status" => "in_progress"},
             Ecto.UUID.generate()
           ) == result

    before = stream(id)
    assert Calls.command(@move, input, Ecto.UUID.generate()) == {:error, "current_task_status"}
    assert Calls.command(@move, input, key) == result

    for changed <- [
          %{input | "status" => "todo"},
          %{input | "expected_status_event_id" => List.last(before).id}
        ] do
      assert Calls.command(@move, changed, key) == {:error, "changed_submission"}
    end

    assert stream(id) == before
  end

  test "a move preserves undated, legacy and precise instants on every cycle" do
    token = member("ben")

    for fields <- [
          %{},
          %{due_at: @friday},
          %{due_kind: "instant", due_at: "2026-12-18T13:00:00.123456Z"}
        ] do
      id = create(token, "crm.create_task", fields, "task_id")
      before = row(query(token, "crm.find_task", %{task_id: id}))

      for status <- ~w(done todo done todo) do
        accepted(command(token, @move, %{task_id: id, status: status}))
        current = row(query(token, "crm.find_task", %{task_id: id}))
        assert Map.take(current, ~w(due_at due_kind)) == Map.take(before, ~w(due_at due_kind))
      end
    end
  end

  test "incomplete, mismatched and out of order histories never authorize a fallback" do
    token = member("ben")
    id = create(token, "crm.create_task", %{}, "task_id")
    accepted(command(token, @move, %{task_id: id, status: "done"}))
    [first, last] = stream(id)
    task = %{task_id: id, status: :done}
    assert %{last_open_status: :todo} = StatusHistory.verify(task, [first, last])

    for rows <- [
          [],
          [first],
          [last],
          [last, first],
          [first, first],
          [first, %{last | stream_version: 3}],
          [first, %{last | contract: "other"}],
          [first, %{last | id: nil}],
          [first, %{last | payload: Map.put(last.payload, "task_id", "other")}],
          [first, %{last | payload: Map.put(last.payload, "status", "unknown")}]
        ] do
      assert StatusHistory.verify(task, rows) == nil
    end
  end

  test "a page reads at most two status events per task despite intervening edits and moves" do
    token = member("ben")
    actor = EhosContract.Actor.credential("ben", CrmWeb.LiveCase.member_capabilities())

    expected =
      for initial <- ["done", "todo", "in_progress"], into: %{} do
        id = create(token, "crm.create_task", %{status: initial}, "task_id")

        if initial != "done" do
          for status <- ["done", initial, "done"] do
            accepted(command(token, @move, %{task_id: id, status: status}))
          end
        end

        for n <- 1..12 do
          accepted(command(token, "crm.edit_task", %{task_id: id, title: "Revised #{n}"}))
        end

        {id, StatusHistory.verify(%{task_id: id, status: :done}, stream(id))}
      end

    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.observe/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    assert {:ok, page} = CrmWeb.RecordQueryImpl.read(actor, "crm.page_tasks", %{view: :done})
    assert Map.new(page.items, &{&1.task_id, &1.move}) == expected
    assert_received {^ref, count}
    assert count <= 2 * map_size(expected)
    refute_received {^ref, _}
  end

  @spec observe(list(), map(), map(), {pid(), reference()}) :: :ok
  def observe(_, _, %{query: query, result: {:ok, %{num_rows: n}}}, {pid, ref})
      when pid == self() do
    if query =~ ~s("ehos_contract_events"), do: send(pid, {ref, n})
    :ok
  end

  def observe(_, _, _, _), do: :ok

  defp refuse(token, input, reason) do
    before = stream(input.task_id)
    assert %{"rejected" => ^reason} = json_response(command(token, @move, input), 422)
    assert stream(input.task_id) == before
  end

  defp stream(id, unit \\ :task), do: Store.read_stream(Crm.Repo, Key.stream(unit, [id]))
end

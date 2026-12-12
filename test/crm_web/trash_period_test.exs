defmodule CrmWeb.TrashPeriodTest do
  use CrmWeb.ApiCase

  alias Crm.Attachments.{AttachmentsTable, FileStore}
  alias Crm.Repo

  alias EhosContract.{
    Actor,
    Clock,
    CommandRecord,
    Implementations,
    Key,
    Personal,
    ProcessManager,
    Rejection,
    Store,
    Subscription,
    Testing,
    TimerJob
  }

  @start ~U[2026-01-01 12:00:00.654321Z]
  @due DateTime.add(@start, 30, :day)
  @new_due DateTime.add(@due, 30, :day)
  @kinds [
    {:person, "people", "add_person", %{name: %{first_name: "Fable"}}},
    {:company, "companies", "add_company", %{name: "Fable"}},
    {:opportunity, "opportunities", "create_opportunity", %{name: "Fable"}},
    {:task, "tasks", "create_task", %{title: "Fable"}},
    {:note, "notes", "create_note", %{title: "Fable"}},
    {:dashboard, "dashboards", "create_dashboard", %{title: "Fable"}},
    {:attachment, "attachments", "attach_file", %{name: "Fable"}}
  ]

  setup do
    assert Repo.config()[:database] == "crm_test#{System.get_env("MIX_TEST_PARTITION")}"
    drain(@start)
    :ok
  end

  for {kind, _, _, _} = spec <- @kinds do
    @record_spec spec
    test "#{kind} gets a full second period when restored and deleted between expiry and dispatch" do
      {peer, record} =
        Clock.at(@start, fn ->
          pair = {trash(@record_spec), trash(@record_spec)}
          drain(@start)
          pair
        end)

      drain(DateTime.add(@due, -1, :second))
      assert firings(record) == []
      assert firings(peer) == []

      Clock.at(@due, fn ->
        assert %{success: 2, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
        [old] = firings(record)
        [first] = firings(peer)
        assert first.payload["token"] == List.last(history(peer)).id
        assert old.type == ProcessManager.elapsed()
        assert old.payload["token"] == List.last(history(record)).id
        act(record, "restore")
        act(record, "delete")
        assert old.position < List.last(history(record)).position
        refute old.payload["token"] == List.last(history(record)).id
        before = history(record)
        intact = snapshot(record)
        assert intact == expected(record, :trash)
        drain(@due)
        assert snapshot(peer) == expected(peer, :gone)
        assert snapshot(record) == intact
        assert history(record) == before

        assert %CommandRecord{
                 issued_by: "pm:empty_trash",
                 outcome: "rejected",
                 invariant: "current_trash_period"
               } =
                 Repo.get_by!(CommandRecord, causation_event_id: old.id)
      end)

      Clock.at(DateTime.add(@new_due, -1, :microsecond), fn ->
        assert %{snoozed: 1, success: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      end)

      assert snapshot(record) == expected(record, :trash)
      assert [_] = firings(record)
      duplicate_and_finish(record, @new_due)
      assert snapshot(peer) == expected(peer, :gone)
    end

    test "#{kind} allows immediate manual destruction after re-deletion only with the grant and no host input" do
      Clock.at(@start, fn ->
        r = trash(@record_spec)
        act(r, "restore")
        act(r, "delete")
        events = history(r)
        capability = "crm.destroy_#{r.kind}"
        denied = EhosContract.Auth.Testing.credential("fixture", [])
        key = Ecto.UUID.generate()
        assert command(denied, capability, r.params, key).status == 403

        for id <- [List.last(events).id, nil, ""] do
          params = Map.put(r.params, "expected_deletion_id", id)
          conn = command(member("fixture"), capability, params)

          assert %{"invalid" => %{"expected_deletion_id" => "supplied"}} =
                   json_response(conn, 422)
        end

        assert history(r) == events
        assert snapshot(r) == expected(r, :trash)
        accepted(command(member("fixture"), capability, r.params, key))
        assert command(denied, capability, r.params, key).status == 403
        assert List.last(history(r)).actor == "actor:fixture"
        drain(@due)
        assert snapshot(r) == expected(r, :gone)
      end)
    end

    test "#{kind} rejects legacy, premature and stale automatic commands even with identical deletion times" do
      r = Clock.at(@start, fn -> trash(@record_spec) end)
      %{module: manager, contract: contract} = Implementations.consumer(r.manager)
      legacy = %{String.to_existing_atom("#{r.kind}_id") => r.id}
      old = List.last(history(r))
      {:ok, [missing]} = manager.purge(legacy)
      assert missing.expected_deletion_id == nil
      {:ok, [stale]} = manager.purge(Map.put(legacy, :deletion_event_id, old.id))

      Clock.at(@start, fn ->
        act(r, "restore")
        act(r, "delete")
      end)

      events = history(r)
      latest = List.last(events)
      assert old.occurred_at == latest.occurred_at
      refute old.id == latest.id
      {:ok, [current]} = manager.purge(Map.put(legacy, :deletion_event_id, latest.id))
      actor = Actor.reaction(:pm, :empty_trash)
      refusal = {:error, %Rejection{invariant: :current_trash_period}}

      Clock.at(DateTime.add(@due, -1, :microsecond), fn ->
        assert EhosContract.dispatch(contract, current, actor: actor) == refusal
      end)

      Clock.at(DateTime.add(@due, 1, :microsecond), fn ->
        assert EhosContract.dispatch(contract, current, actor: Actor.reaction(:pm, :other)) ==
                 {:error, :not_declared}

        assert EhosContract.dispatch(contract, missing, actor: actor) == refusal

        assert {:error, {:invalid, [expected_deletion_id: :type]}} =
                 EhosContract.dispatch(contract, %{current | expected_deletion_id: ""},
                   actor: actor
                 )

        key = Ecto.UUID.generate()

        for _ <- 1..2 do
          assert EhosContract.dispatch(contract, stale, actor: actor, idempotency_key: key) ==
                   refusal
        end

        assert history(r) == events
        assert snapshot(r) == expected(r, :trash)
        drain(DateTime.add(@due, 1, :microsecond))
        assert snapshot(r) == expected(r, :gone)
        assert [firing] = firings(r)
        assert firing.payload["token"] == latest.id
      end)
    end
  end

  test "a restore committed after firing leaves the person active and the file intact" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)

    Clock.at(@due, fn ->
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      assert [_] = firings(r)
      act(r, "restore")
    end)

    drain(@due)
    drain(@new_due)
    assert snapshot(r) == expected(r, :active)
  end

  test "rebuilding the manager preserves the replacement timer and duplicate firing destroys once" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)

    Clock.at(@due, fn ->
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      act(r, "restore")
      act(r, "delete")
      assert :ok == Subscription.rebuild(Repo, r.manager)
    end)

    drain(@due)
    drain(DateTime.add(@new_due, -1, :second))
    assert snapshot(r) == expected(r, :trash)
    assert [_] = firings(r)
    duplicate_and_finish(r, @new_due)
  end

  test "normal expiry after duplicate firing destroys only once" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)
    duplicate_and_finish(r, @due)
  end

  test "a queued restore and new deletion before firing cancel the old token" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)
    at = DateTime.add(@due, -1, :day)

    Clock.at(at, fn ->
      act(r, "restore")
      act(r, "delete")
    end)

    drain(@due)
    assert firings(r) == []
    assert snapshot(r) == expected(r, :trash)
    duplicate_and_finish(r, DateTime.add(at, 30, :day))
  end

  test "a late subscription cannot use duplicate stale firings even when both deadlines have passed" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)

    previous = List.last(history(r))

    Clock.at(@due, fn ->
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      [old] = firings(r)
      act(r, "restore")

      build_conn()
      |> put_req_header("authorization", "Bearer " <> member("fixture"))
      |> put_req_header("x-correlation-id", previous.correlation_id)
      |> put_req_header("content-type", "application/json")
      |> post("/api/commands/crm.delete_person", Jason.encode!(r.params))
      |> accepted()

      assert List.last(history(r)).correlation_id == old.correlation_id
      assert old.causation_id == previous.id
      args = Map.put(old.payload, "at", DateTime.to_iso8601(@due))
      assert :ok == TimerJob.perform(%Oban.Job{args: args})
      assert [^old, duplicate] = firings(r)
      assert duplicate.payload == old.payload
    end)

    latest = List.last(history(r)).id
    # Process the backlog first without running new jobs. Only the new timer can act.
    assert %{failing: []} = Testing.drain(at: @new_due, only: r.manager)
    assert snapshot(r) == expected(r, :trash)
    drain(@new_due)
    assert List.last(firings(r)).payload["token"] == latest
    assert snapshot(r) == expected(r, :gone)
  end

  test "a rebuild without a queued job cannot recover an overdue deletion" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    original = history(r)
    # The manager has yet to see Deleted. Replaying a due timer skips scheduling it.
    Clock.at(@due, fn -> assert :ok == Subscription.rebuild(Repo, r.manager) end)
    drain(@new_due)
    assert firings(r) == []
    assert history(r) == original
    assert snapshot(r) == expected(r, :trash)
  end

  test "a pending job at the deadline survives a manager rebuild" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)
    Clock.at(@due, fn -> assert :ok == Subscription.rebuild(Repo, r.manager) end)
    drain(@due)
    assert [_] = firings(r)
    assert snapshot(r) == expected(r, :gone)
  end

  test "rebuilding over an unhandled current firing consumes it without dispatch" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)

    Clock.at(@due, fn ->
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      assert [_] = firings(r)
      assert :ok == Subscription.rebuild(Repo, r.manager)
    end)

    drain(@due)
    drain(@new_due)
    assert [firing] = firings(r)
    assert firing.payload["token"] == List.last(history(r)).id
    assert Repo.get_by(CommandRecord, causation_event_id: firing.id) == nil
    assert snapshot(r) == expected(r, :trash)
  end

  test "the engine selects only purge jobs and keeps the original worker for reconciliation" do
    conf = Oban.config()
    manager = "crm.people:process_manager:empty_trash"
    timer = %{"at" => DateTime.to_iso8601(@due), "token" => Ecto.UUID.generate()}

    for {key, name} <- [
          {manager, "purge"},
          {manager, "other"},
          {"crm.other:process_manager:empty_trash", "purge"}
        ] do
      job = TimerJob.job(key, "fixture", name, timer)
      assert {:ok, _} = Oban.insert(Ecto.Changeset.put_change(job, :state, "available"))
    end

    {:ok, meta} = conf.engine.init(conf, queue: "events", limit: 3)
    assert {:ok, {_, jobs}} = conf.engine.fetch_jobs(conf, meta, %{})

    assert Enum.sort(Enum.map(jobs, & &1.worker)) == [
             "Crm.TrashTimer",
             "EhosContract.TimerJob",
             "EhosContract.TimerJob"
           ]

    wrapped = Enum.find(jobs, &(&1.worker == "Crm.TrashTimer"))
    assert %{"process_manager" => ^manager, "timer" => "purge"} = wrapped.args
    stored = Repo.get!(Oban.Job, wrapped.id)
    assert stored.worker == "EhosContract.TimerJob"
    assert stored.args == wrapped.args
  end

  test "a replacement job run half a second early must snooze until its exact deadline" do
    r = Clock.at(@start, fn -> trash(hd(@kinds)) end)
    drain(@start)
    at = DateTime.add(@start, 1, :day)

    Clock.at(at, fn ->
      act(r, "restore")
      act(r, "delete")
    end)

    drain(at)
    drain(@due)
    assert firings(r) == []
    deadline = DateTime.add(at, 30, :day)
    early = DateTime.add(deadline, -500, :millisecond)

    Clock.at(early, fn ->
      assert %{snoozed: 1, success: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      assert firings(r) == []
      drain(early)
      assert snapshot(r) == expected(r, :trash)
    end)

    drain(deadline)
    assert snapshot(r) == expected(r, :gone)
  end

  defp duplicate_and_finish(r, at) do
    Clock.at(at, fn ->
      token = List.last(history(r)).id
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :events, with_scheduled: true)
      original = List.last(firings(r))
      assert original.payload["token"] == token
      args = Map.put(original.payload, "at", DateTime.to_iso8601(at))
      assert :ok == TimerJob.perform(%Oban.Job{args: args})
      assert [^original, duplicate] = Enum.take(firings(r), -2)
      assert duplicate.payload == original.payload
      drain(at)
      assert :ok == TimerJob.perform(%Oban.Job{args: args})
      drain(at)
      assert List.last(firings(r)) == duplicate
      assert snapshot(r) == expected(r, :gone)
      destroyed = List.last(history(r))
      assert destroyed.actor == "pm:empty_trash"
      assert destroyed.occurred_at == at
      assert Repo.get!(CommandRecord, destroyed.command_id).causation_event_id == original.id
    end)
  end

  defp trash({kind, plural, create_cmd, attrs}) do
    key = "#{kind}_id"
    {id, file} = insert_record(kind, key, create_cmd, attrs)

    r = %{
      kind: kind,
      id: id,
      file: file,
      params: %{key => id},
      manager: "crm.#{plural}:process_manager:empty_trash"
    }

    act(r, "delete")
    r
  end

  defp insert_record(:attachment, _, _, _) do
    owner = create(member("fixture"), "crm.add_company", %{name: "Fable"}, "company_id")
    f = attach("company_id", owner)
    {f.id, f}
  end

  defp insert_record(kind, key, cmd, attrs) do
    id = create(member("fixture"), "crm." <> cmd, attrs, key)
    {id, if(kind != :dashboard, do: attach(key, id))}
  end

  defp attach(key, id) do
    {:ok, file} = FileStore.store("fictional", nil)
    attrs = Map.put(%{file_id: file, name: "Fable"}, key, id)
    attachment = create(member("fixture"), "crm.attach_file", attrs, "attachment_id")
    assert {:ok, _, ^id, :active} = AttachmentsTable.target(attachment)
    %{id: attachment, file: file}
  end

  defp act(r, verb), do: accepted(command(member("fixture"), "crm.#{verb}_#{r.kind}", r.params))

  defp snapshot(r) do
    phase =
      case row(query(member("fixture"), "crm.find_#{r.kind}", r.params)) do
        nil -> :gone
        %{"deleted_at" => at} when is_binary(at) -> :trash
        _ -> :active
      end

    %{
      phase: phase,
      destroyed: Enum.count(history(r), &String.ends_with?(&1.type, ".destroyed")),
      erased:
        r.kind == :person and
          MapSet.member?(Personal.erased_among(Repo, [{:person, r.id}]), {"person", r.id}),
      file: file_state(r.file)
    }
  end

  defp expected(r, phase) do
    gone = phase == :gone

    %{
      phase: phase,
      destroyed: if(gone, do: 1, else: 0),
      erased: gone and r.kind == :person,
      file: if(r.file, do: if(gone, do: :gone, else: :intact))
    }
  end

  defp file_state(nil), do: nil

  defp file_state(f) do
    case {AttachmentsTable.target(f.id), FileStore.claimed?(f.file), FileStore.bytes(f.file)} do
      {{:ok, _, _, _}, true, "fictional"} -> :intact
      {:gone, false, nil} -> :gone
      _ -> :inconsistent
    end
  end

  defp history(r), do: Store.read_stream(Repo, Key.stream(r.kind, [r.id]), 0)

  defp firings(r),
    do: Store.read_stream(Repo, ProcessManager.stream(r.manager, Key.join([r.id])), 0)

  defp drain(at), do: assert(%{failing: []} = Testing.drain(at: at))
end

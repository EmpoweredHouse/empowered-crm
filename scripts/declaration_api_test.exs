defmodule Crm.DeclarationApiTest do
  use CrmWeb.ApiCase

  @tasks System.get_env("DECLARATION_TASKS") == "true"
  @commands System.fetch_env!("DECLARATION_COMMANDS") |> Jason.decode!()
  @queries System.get_env("DECLARATION_QUERIES", "{}") |> Jason.decode!()
  @receipt System.fetch_env!("DECLARATION_RECEIPT")

  @refusals System.fetch_env!("DECLARATION_REFUSALS") |> Jason.decode!()

  setup do
    grants =
      for contract <- contracts(),
          {name, grant} <- EhosContract.Model.capabilities(contract),
          into: %{},
          do: {name, grant}

    ordinary = for {name, grant} <- grants, "crm.member" in grant.roles, do: name

    {:ok,
     grants: grants,
     ordinary: ordinary,
     member: EhosContract.Auth.Testing.credential("declaration-member", ordinary),
     denied: EhosContract.Auth.Testing.credential("declaration-reader", [])}
  end

  @aggregate System.get_env("DECLARATION_AGGREGATE", "null") |> Jason.decode!()

  if @aggregate do
    import Ecto.Query
    alias EhosContract.{Consumer, Event, Model, ScenarioCase}

    for example <- @aggregate["examples"] do
      test "reviewed aggregate #{example["title"]}", ctx do
        example = unquote(Macro.escape(example))
        runtime = example["runtime"]
        {model, unit, key} = target()
        {id, rows} = setup_history(ctx, model, unit, key, runtime["setup"])
        params = resolve(runtime["input"], rows)
        assert params[key] == id
        capability = capability(model, unit, @aggregate["command"])
        send_request = &command(&1, capability, params, Ecto.UUID.generate())
        before = events()
        assert post(build_conn(), "/api/commands/" <> capability, params).status == 401
        assert events() == before
        assert send_request.(ctx.denied).status == 403
        assert events() == before
        fixture = %{read_grants: runtime["reads"]}
        authorized(ctx, capability, fixture, send_request)
        assert events() == before

        token =
          EhosContract.Auth.Testing.credential("declaration-member", [
            capability | runtime["reads"]
          ])

        if rule = example["rejected"] do
          assert json_response(send_request.(token), 422) == %{"rejected" => rule}
          assert events() == before
        else
          check_effect(token, capability, params, runtime, rows, model, unit, key)
        end

        record([
          "aggregate",
          @aggregate["contract"],
          @aggregate["command"],
          example["title"],
          example["rejected"]
        ])
      end
    end

    test "historical events fold through the real aggregate" do
      {model, unit, key} = target()
      [impl] = ScenarioCase.implementations(model, :aggregate, unit.name, nil)
      module = Module.concat(Model.module_for(model, :aggregate, unit.name), State)
      history = @aggregate["history"]
      initial = struct!(module, [{hd(unit.identity), "historical"}])

      rows =
        for {step, position} <- Enum.with_index(history["events"], 1) do
          declaration = event(model, unit, step["event"])

          %Event{
            contract: model.id,
            type: declaration.type,
            id: Ecto.UUID.generate(),
            position: position,
            stream_version: position,
            schema_version: declaration.schema_version,
            actor: "prior-member",
            occurred_at: ~U[2026-12-18 00:00:00.000000Z],
            payload: Map.put_new(step["data"], key, "historical")
          }
        end

      state =
        Enum.reduce(rows, initial, fn row, state ->
          assert row.payload[key] == "historical"
          impl.evolve(state, Consumer.decode!(row))
        end)

      expected = resolve(history["state"], rows)
      actual = state |> Map.from_struct() |> Jason.encode!() |> Jason.decode!()
      assert actual[key] == "historical"
      assert Map.take(actual, Map.keys(expected)) == expected
      assert events() == []
      record(["history", model.id, @aggregate["command"]])
    end

    defp target do
      [model] =
        for contract <- contracts(),
            model = Model.fetch(contract),
            model.id == @aggregate["contract"],
            do: model

      [unit] = Enum.filter(model.units, &(to_string(&1.name) == @aggregate["aggregate"]))
      [key] = unit.identity
      {model, unit, to_string(key)}
    end

    defp capability(model, unit, name) do
      [cmd] = Enum.filter(model.commands, &(&1.unit == unit.name and to_string(&1.name) == name))
      capability = "crm." <> to_string(cmd.name)
      %{kind: :command} = Map.fetch!(Model.capabilities(model), capability)
      capability
    end

    defp event(model, unit, name) do
      [declaration] =
        Enum.filter(model.events, &(&1.unit == unit.name and to_string(&1.name) == name))

      declaration
    end

    defp setup_history(ctx, model, unit, key, steps) do
      Enum.reduce(steps, {nil, []}, fn step, {id, rows} ->
        cap = capability(model, unit, step["command"])
        params = resolve(step["input"], rows)
        response = command(ctx.member, cap, params, Ecto.UUID.generate()) |> json_response(200)
        current = Map.fetch!(response["identity"], key)
        assert is_binary(current) and (is_nil(id) or id == current)
        [row] = events() -- rows
        assert row.contract == model.id and row.payload[key] == current
        {current, events()}
      end)
    end

    defp events, do: Crm.Repo.all(from(e in Event, order_by: e.position))

    defp resolve(%{"$event" => index}, rows), do: Enum.fetch!(rows, index).id
    defp resolve(%{"$identity" => key}, rows), do: Map.fetch!(hd(rows).payload, key)

    defp resolve(data, rows) when is_map(data),
      do: Map.new(data, fn {k, v} -> {k, resolve(v, rows)} end)

    defp resolve(data, rows) when is_list(data), do: Enum.map(data, &resolve(&1, rows))
    defp resolve(value, _), do: value

    defp check_effect(token, cap, params, runtime, rows, model, unit, key) do
      request = Ecto.UUID.generate()
      send_request = &json_response(command(token, cap, &1, request), 200)
      result = send_request.(params)
      appended = events()
      assert Enum.drop(appended, -1) == rows
      row = List.last(appended)
      assert row.actor == "actor:declaration-member" and row.contract == model.id
      assert row.type == event(model, unit, runtime["event"]).type
      assert row.position > List.last(rows).position and row.stream_id == hd(rows).stream_id
      assert row.stream_version == List.last(rows).stream_version + 1
      assert row.payload == resolve(runtime["payload"], rows)
      assert row.payload[key] == params[key]
      assert result["identity"] == %{key => params[key]}
      assert result["command_id"] == row.command_id and is_binary(row.command_id)
      assert result["positions"] == [row.position] and result["position"] == row.position
      assert result["events"] == [%{"type" => row.type, "position" => row.position}]
      assert result["duplicate"] == false
      duplicate = Map.replace!(result, "duplicate", true)
      assert send_request.(params) == duplicate
      assert events() == appended
      changed = resolve(runtime["changed"], rows)
      assert changed[key] == params[key]

      assert Enum.any?(changed, fn {k, v} ->
               Map.has_key?(row.payload, k) and row.payload[k] != v and
                 params[k] == row.payload[k]
             end)

      assert send_request.(changed) == duplicate
      assert events() == appended
    end
  end

  for {name, rules} <- @refusals, rule <- rules do
    test "#{name} refuses #{rule} without writing", ctx do
      name = unquote(name)
      rule = unquote(rule)
      capability = "crm." <> name
      fixture = refusal_fixture(name, rule, ctx.member)
      request = fixture |> Map.fetch!(:refusals) |> Map.fetch!(rule)

      token =
        authorized(
          ctx,
          capability,
          fixture,
          &command(&1, capability, request, Ecto.UUID.generate())
        )

      before = count_events()
      response = command(token, capability, request, Ecto.UUID.generate())
      assert json_response(response, 422) == %{"rejected" => rule}
      assert count_events() == before
      record([name, rule])
    end
  end

  if @tasks do
    defp refusal_fixture(name, _, member), do: command_fixture(name, member)

    defp command_fixture(name, member) do
      params =
        case name do
          "create_task" ->
            %{due_kind: "calendar_day", due_at: "2026-12-18T00:00:00Z"}

          "edit_task" ->
            id = create(member, "crm.create_task", %{title: "Friday"}, "task_id")
            %{task_id: id, due_kind: "instant", due_at: "2026-12-18T14:30:00.123456Z"}
        end

      invalid = %{params | due_kind: "calendar_day", due_at: "2026-12-18T12:00:00Z"}

      %{
        success: params,
        rejection: Map.delete(params, :due_at),
        refusals: %{"valid_task_deadline" => invalid}
      }
    end

    test "v1 task events without a kind replay and rebuild without reinterpreting their timestamps",
         %{member: member} do
      import Ecto.Query
      alias Crm.Tasks.TasksTable
      alias EhosContract.{Consumer, Event, Subscription, Testing}

      day = "2026-12-18T00:00:00Z"
      instant = "2026-12-18T14:30:00.123456Z"
      id = create(member, "crm.create_task", %{due_at: day}, "task_id")
      first = task(member, id)
      assert_deadline(first, day, nil)

      accepted(
        command(member, "crm.edit_task", %{task_id: id, due_at: instant}, Ecto.UUID.generate())
      )

      last = task(member, id)
      assert_deadline(last, instant, nil)

      # Decode the historical payload shape in memory. Never rewrite a stored row.
      [created, edited] =
        for row <-
              Crm.Repo.all(
                from(e in Event, where: e.contract == "crm.tasks", order_by: e.position)
              ) do
          assert row.schema_version == 1
          Consumer.decode!(%{row | payload: Map.delete(row.payload, "due_kind")})
        end

      assert :ok = TasksTable.reset()
      assert :ok = TasksTable.created(created)
      assert task(member, id) == first
      assert :ok = TasksTable.edited(edited)
      assert task(member, id) == last

      key = "crm.tasks:read_model:tasks"
      Subscription.register!(Crm.Repo)
      assert :ok = Subscription.rebuild(Crm.Repo, key)
      assert %{failing: []} = Testing.drain(only: [key])
      assert task(member, id) == last
      assert count_events() == 2
      record(["history", "crm.tasks"])
    end

    defp task(member, id), do: row(query(member, "crm.find_task", %{task_id: id}))

    defp assert_deadline(row, time, kind) do
      assert Map.fetch!(row, "due_kind") == kind
      assert {:ok, actual, _} = DateTime.from_iso8601(row["due_at"])
      assert {:ok, expected, _} = DateTime.from_iso8601(time)
      assert DateTime.compare(actual, expected) == :eq
    end

    defp check_success(token, capability, params, before) do
      key = Ecto.UUID.generate()
      response = command(token, capability, params, key) |> json_response(200)
      assert count_events() == before + 1
      assert response["duplicate"] == false

      assert command(token, capability, params, key) |> json_response(200) ==
               Map.replace!(response, "duplicate", true)

      assert count_events() == before + 1
      id = params[:task_id] || response["identity"]["task_id"]
      assert_deadline(task(token, id), params.due_at, params.due_kind)
    end
  else
    defp command_fixture(name, member), do: Crm.DeclarationFixtures.requests(name, member)

    defp check_success(token, capability, params, before) do
      assert command(token, capability, params, Ecto.UUID.generate()).status == 200
      assert count_events() > before
    end
  end

  if not @tasks and map_size(@refusals) > 0 do
    defp refusal_fixture(name, rule, member) do
      module = Crm.DeclarationFixtures

      if Code.ensure_loaded?(module) and function_exported?(module, :refusal, 3),
        do: apply(module, :refusal, [name, rule, member]),
        else: module.requests(name, member)
    end
  end

  defp record(result), do: File.write!(@receipt, Jason.encode!(result) <> "\n", [:append])

  defp authorized(ctx, capability, fixture, send_request) do
    reads = Map.get(fixture, :read_grants, [])
    assert is_list(reads) and Enum.uniq(reads) == reads

    for read <- reads do
      assert read != capability and read in ctx.ordinary and
               match?(%{kind: :query, scope: nil}, ctx.grants[read]),
             "invalid companion grant"
    end

    required = [capability | reads]
    before = count_events()

    {subject, grants} =
      if capability in ctx.ordinary do
        {"declaration-member", ctx.ordinary}
      else
        assert send_request.(ctx.member).status == 403
        assert count_events() == before
        {"declaration-authorized", required}
      end

    for grant <- required do
      reduced = EhosContract.Auth.Testing.credential(subject, grants -- [grant])
      assert send_request.(reduced).status == 403, "allowed without #{grant}"
      assert count_events() == before
    end

    EhosContract.Auth.Testing.credential(subject, grants)
  end

  test "commands succeed before their dependent queries", ctx do
    commands =
      for name <- @commands do
        capability = "crm." <> name
        requests = command_fixture(name, ctx.member)
        %{success: params, rejection: invalid} = requests

        token =
          authorized(
            ctx,
            capability,
            requests,
            &command(&1, capability, params, Ecto.UUID.generate())
          )

        before = count_events()
        assert post(build_conn(), "/api/commands/" <> capability, params).status == 401
        assert count_events() == before
        assert command(ctx.denied, capability, params, Ecto.UUID.generate()).status == 403
        assert count_events() == before

        refused = command(token, capability, invalid, Ecto.UUID.generate())
        assert refused.status == 422

        if @tasks,
          do: assert(json_response(refused, 422) == %{"rejected" => "valid_task_deadline"})

        assert count_events() == before

        check_success(token, capability, params, before)
        name
      end

    unless @aggregate, do: record(["success", commands, Enum.sort(check_queries(ctx))])
  end

  if @queries == %{} do
    defp check_queries(_), do: []
  else
    defp check_queries(ctx) do
      for {name, required} <- @queries do
        capability = "crm." <> name

        fixture = Crm.DeclarationFixtures.requests(name, ctx.member)
        %{success: input, expected: expected} = fixture

        params = Map.new(input, fn {key, value} -> {to_string(key), value} end)
        before = count_events()
        assert get(build_conn(), "/api/queries/" <> capability, params).status == 401
        assert count_events() == before
        assert query(ctx.denied, capability, params).status == 403
        assert count_events() == before

        token = authorized(ctx, capability, fixture, &query(&1, capability, params))

        for key <- Map.keys(required) do
          assert Map.has_key?(params, key)
          response = query(token, capability, Map.delete(params, key))
          assert json_response(response, 422) == %{"invalid" => %{key => "required"}}
          assert count_events() == before
        end

        response = query(token, capability, params) |> json_response(200)
        assert count_events() == before
        assert_rows(response, List.wrap(expected))
        name
      end
    end

    defp assert_rows(response, expected) do
      assert [first | _] = expected
      assert is_map(first) and map_size(first) > 0
      keys = Enum.sort(Map.keys(first))
      assert Enum.all?(keys, &is_binary/1)

      assert Enum.all?(expected, &(Enum.sort(Map.keys(&1)) == keys))

      assert Enum.uniq(expected) == expected

      rows =
        case response do
          %{"row" => row} when not is_map_key(response, "rows") -> [row]
          %{"rows" => rows} when is_list(rows) and not is_map_key(response, "row") -> rows
        end

      assert Enum.all?(rows, &is_map/1), "unexpected query rows"
      actual = Enum.map(rows, &Map.take(&1, keys))
      assert Enum.sort(actual) === Enum.sort(expected), "unexpected query rows"
    end
  end

  defp count_events, do: Crm.Repo.aggregate("ehos_contract_events", :count)
end

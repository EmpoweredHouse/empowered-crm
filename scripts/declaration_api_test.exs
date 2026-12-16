defmodule Crm.DeclarationApiTest do
  use CrmWeb.ApiCase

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

  if map_size(@refusals) > 0 do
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
        requests = Crm.DeclarationFixtures.requests(name, ctx.member)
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

        assert command(token, capability, invalid, Ecto.UUID.generate()).status == 422
        assert count_events() == before

        assert command(token, capability, params, Ecto.UUID.generate()).status == 200
        assert count_events() > before
        name
      end

    record(["success", commands, Enum.sort(check_queries(ctx))])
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

defmodule Crm.DeclarationApiTest do
  use CrmWeb.ApiCase

  @commands System.fetch_env!("DECLARATION_COMMANDS") |> Jason.decode!()
  @queries System.get_env("DECLARATION_QUERIES", "{}") |> Jason.decode!()
  @receipt System.fetch_env!("DECLARATION_RECEIPT")

  test "each new capability accepts a credential and refuses invalid requests without writing" do
    refusals = System.fetch_env!("DECLARATION_REFUSALS") |> Jason.decode!()

    ordinary =
      for contract <- contracts(),
          {capability, grant} <- EhosContract.Model.capabilities(contract),
          "crm.member" in grant.roles,
          do: capability

    member_token = EhosContract.Auth.Testing.credential("declaration-member", ordinary)
    denied = EhosContract.Auth.Testing.credential("declaration-reader", [])

    for name <- @commands do
      capability = "crm." <> name

      token =
        if capability in ordinary,
          do: member_token,
          else: EhosContract.Auth.Testing.credential("declaration-authorized", [capability])

      requests = Crm.DeclarationFixtures.requests(name, member_token)
      %{success: params, rejection: invalid} = requests

      before = count_events()
      assert post(build_conn(), "/api/commands/" <> capability, params).status == 401
      assert count_events() == before
      assert command(denied, capability, params, Ecto.UUID.generate()).status == 403
      assert count_events() == before

      unless capability in ordinary do
        assert command(member_token, capability, params, Ecto.UUID.generate()).status == 403
        assert count_events() == before
      end

      assert command(token, capability, invalid, Ecto.UUID.generate()).status == 422
      assert count_events() == before

      for invariant <- Map.get(refusals, name, []) do
        request = requests |> Map.fetch!(:refusals) |> Map.fetch!(invariant)
        response = command(token, capability, request, Ecto.UUID.generate())
        assert json_response(response, 422) == %{"rejected" => invariant}
        assert count_events() == before
      end

      assert command(token, capability, params, Ecto.UUID.generate()).status == 200
      assert count_events() > before
    end

    check_queries(ordinary, member_token, denied)
    File.write!(@receipt, "passed")
  end

  if @queries == %{} do
    defp check_queries(_, _, _), do: :ok
  else
    defp check_queries(ordinary, member_token, denied) do
      for {name, required} <- @queries do
        capability = "crm." <> name

        fixture = Crm.DeclarationFixtures.requests(name, member_token)
        %{success: input, expected: expected} = fixture
        reads = Map.get(fixture, :read_grants, [])

        params = Map.new(input, fn {key, value} -> {to_string(key), value} end)
        before = count_events()
        assert get(build_conn(), "/api/queries/" <> capability, params).status == 401
        assert count_events() == before
        assert query(denied, capability, params).status == 403
        assert count_events() == before

        token =
          if capability in ordinary do
            assert Enum.uniq(reads) == reads
            assert Enum.all?(reads, &(&1 in ordinary and &1 != capability))

            for grant <- [capability | reads] do
              reduced =
                EhosContract.Auth.Testing.credential("declaration-member", ordinary -- [grant])

              assert query(reduced, capability, params).status == 403, "allowed without #{grant}"
              assert count_events() == before
            end

            member_token
          else
            assert reads == []
            assert query(member_token, capability, params).status == 403
            assert count_events() == before
            EhosContract.Auth.Testing.credential("declaration-query", [capability])
          end

        for key <- Map.keys(required) do
          assert Map.has_key?(params, key)
          response = query(token, capability, Map.delete(params, key))
          assert json_response(response, 422) == %{"invalid" => %{key => "required"}}
          assert count_events() == before
        end

        response = query(token, capability, params) |> json_response(200)
        assert count_events() == before
        assert_rows(response, List.wrap(expected))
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

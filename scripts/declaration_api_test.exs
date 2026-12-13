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

        %{success: input, expected: expected} =
          Crm.DeclarationFixtures.requests(name, member_token)

        params = Map.new(input, fn {key, value} -> {to_string(key), value} end)
        assert map_size(expected) > 0
        before = count_events()
        assert get(build_conn(), "/api/queries/" <> capability, params).status == 401
        assert count_events() == before
        assert query(denied, capability, params).status == 403
        assert count_events() == before

        unless capability in ordinary do
          assert query(member_token, capability, params).status == 403
          assert count_events() == before
        end

        token = EhosContract.Auth.Testing.credential("declaration-query", [capability])

        for key <- Map.keys(required) do
          assert Map.has_key?(params, key)
          response = query(token, capability, Map.delete(params, key))
          assert json_response(response, 422) == %{"invalid" => %{key => "required"}}
          assert count_events() == before
        end

        response = query(token, capability, params) |> json_response(200)
        assert count_events() == before
        rows = Map.get(response, "rows", [response["row"]])
        assert Enum.any?(rows, &(is_map(&1) and Map.take(&1, Map.keys(expected)) == expected))
      end
    end
  end

  defp count_events, do: Crm.Repo.aggregate("ehos_contract_events", :count)
end

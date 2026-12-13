defmodule Crm.DeclarationApiTest do
  use CrmWeb.ApiCase

  @commands System.fetch_env!("DECLARATION_COMMANDS") |> Jason.decode!()
  @receipt System.fetch_env!("DECLARATION_RECEIPT")

  test "each new capability accepts a credential and refuses invalid requests without writing" do
    token = member("declaration-member")
    denied = EhosContract.Auth.Testing.credential("declaration-reader", [])

    for name <- @commands do
      capability = "crm." <> name
      %{success: params, rejection: invalid} = Crm.DeclarationFixtures.requests(name, token)
      before = count_events()
      assert post(build_conn(), "/api/commands/" <> capability, params).status == 401
      assert count_events() == before
      assert command(denied, capability, params, Ecto.UUID.generate()).status == 403
      assert count_events() == before
      assert command(token, capability, invalid, Ecto.UUID.generate()).status == 422
      assert count_events() == before
      assert command(token, capability, params, Ecto.UUID.generate()).status == 200
      assert count_events() > before
    end

    File.write!(@receipt, "passed")
  end

  defp count_events, do: Crm.Repo.aggregate("ehos_contract_events", :count)
end

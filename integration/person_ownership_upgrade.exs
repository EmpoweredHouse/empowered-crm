# Run each phase on the release named in docs/operations.md, on one disposable database.
ExUnit.start()

defmodule Crm.PersonOwnershipUpgradeTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias EhosContract.{Subscription, SubscriptionRecord}

  @key "crm.people:read_model:person_ownership"
  @claim "crm.claim_person_ownership"

  test "a populated upgrade and an old writer window require ordered replay" do
    assert "crm_testgro74upgrade" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    run(System.argv(), member("upgrade"))
  end

  defp run(["populate"], token) do
    assert Repo.aggregate(EhosContract.Event, :count) == 0
    create(token, "crm.add_person", %{}, "person_id")
  end

  defp run(["upgrade"], token) do
    [person] = people(token)
    register_running()
    assert ownership(token, person) == nil
    assert command(token, @claim, person).status == 422
    rebuild()
    assert %{"owner_id" => nil} = ownership(token, person)
    accepted(command(token, @claim, person))
    assert %{"owner_id" => "upgrade"} = ownership(token, person)
  end

  defp run(["old-writer"], token) do
    [person] = people(token)

    assert_raise ArgumentError, ~r/crm\.people\.ownership_claimed/, fn ->
      command(token, "crm.edit_person", person)
    end

    create(token, "crm.add_person", %{}, "person_id")
  end

  defp run(["recover"], token) do
    register_running()
    records = people(token)
    assert length(records) == 2
    assert Enum.count(records, &is_nil(ownership(token, &1))) == 1

    for _ <- 1..2 do
      rebuild()
      assert Enum.sort(Enum.map(records, &ownership(token, &1)["owner_id"])) == [nil, "upgrade"]
    end
  end

  defp people(token),
    do:
      for(
        %{"person_id" => id} <- rows(query(token, "crm.list_people", %{})),
        do: %{person_id: id}
      )

  defp ownership(token, person), do: row(query(token, "crm.find_person_ownership", person))

  defp register_running do
    Subscription.register!(Repo)
    assert Repo.get!(SubscriptionRecord, @key).status == "running"
  end

  defp rebuild do
    assert :ok = Subscription.rebuild(Repo, @key)
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
    assert Repo.get!(SubscriptionRecord, @key).status == "running"
  end
end

ExUnit.start()

defmodule Crm.CustomValuesUpgradeTest do
  use ExUnit.Case
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias EhosContract.{Testing, Subscription, SubscriptionRecord}

  test "pre-existing records and surviving sealed values rebuild in order" do
    assert "crm_testgro241upgrade" <> suffix = Repo.config()[:database]
    assert suffix != ""
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    token = member("upgrade")
    run(System.argv(), token)
  end

  defp run(["populate"], token) do
    assert Repo.aggregate(EhosContract.Event, :count) == 0

    for {action, key} <- [
          {"add_company", "company_id"},
          {"add_person", "person_id"},
          {"create_opportunity", "opportunity_id"}
        ],
        do: create(token, "crm." <> action, %{}, key)
  end

  defp run(["upgrade"], token) do
    Subscription.register!(Repo)

    for {k, p} <- [
          {"company", "companies"},
          {"person", "people"},
          {"opportunity", "opportunities"}
        ] do
      [legacy] = rows(query(token, "crm.list_" <> p, %{}))
      id = legacy[k <> "_id"]
      rebuild(k, p)
      %{success: input} = Crm.DeclarationFixtures.requests("set_#{k}_custom_value", token)
      params = %{record_ids: id, field_id: input["field_id"]}
      current = fn -> rows(query(token, "crm.list_#{k}_custom_values", params)) end
      assert [%{"revision" => 0, "status" => "never_entered"}] = current.()

      for target <- [id, input[k <> "_id"]] do
        accepted(command(token, "crm.set_#{k}_custom_value", Map.put(input, k <> "_id", target)))
      end

      saved = current.()
      assert [%{"revision" => 1, "status" => "set"}] = saved
      dead = Map.take(input, [k <> "_id"])
      accepted(command(token, "crm.delete_" <> k, dead))
      accepted(command(token, "crm.destroy_" <> k, dead))
      assert %{failing: []} = Testing.drain()

      for _ <- 1..2 do
        rebuild(k, p)
        assert current.() == saved

        for table <- ["#{k}_custom_values", "#{k}_custom_value_changes"] do
          assert [[0]] =
                   Repo.query!("SELECT count(*) FROM #{table} WHERE record_id=$1", [
                     dead[k <> "_id"]
                   ]).rows
        end

        assert [[0]] =
                 Repo.query!(
                   "SELECT count(*) FROM ehos_contract_subject_keys WHERE subject_id=$1",
                   [dead[k <> "_id"]]
                 ).rows
      end
    end
  end

  defp rebuild(k, p) do
    for model <- ["#{k}_custom_values", "#{k}_custom_value_changes"] do
      key = "crm.#{p}:read_model:#{model}"
      assert :ok = Subscription.rebuild(Repo, key)
      assert %{failing: []} = Testing.drain(only: [key])
      assert Repo.get!(SubscriptionRecord, key).status == "running"
    end
  end
end

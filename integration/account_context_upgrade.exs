ExUnit.start()

defmodule Crm.AccountContextUpgradeTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  import Ecto.Query
  alias Crm.Repo
  alias EhosContract.{Consumer, Event, Subscription, SubscriptionRecord, Testing}

  @key "crm.companies:read_model:account_contexts"

  test "old events start empty, and rebuild after erasure keeps only the surviving company" do
    assert "crm_testgro75upgrade" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    run(System.argv(), member("upgrade"))
  end

  defp run(["populate"], t) do
    assert Repo.aggregate(Event, :count) == 0
    for name <- ["East", "West"], do: create(t, "crm.add_company", %{name: name}, "company_id")
  end

  defp run(["upgrade"], t) do
    [a, b] = rows(query(t, "crm.list_companies", %{})) |> Enum.map(& &1["company_id"])
    Subscription.register!(Repo)
    assert context(t, a) == nil
    rebuild(t, a)

    for id <- [a, b] do
      assert %{
               "brief" => "",
               "rating" => nil,
               "tags" => [],
               "brief_revision" => 0,
               "rating_revision" => 0,
               "tags_revision" => 0
             } = context(t, id)

      p = %{company_id: id, expected_revision: 0}
      accepted(command(t, "crm.set_account_brief", Map.put(p, :brief, "Renewal")))
      accepted(command(t, "crm.set_account_tags", Map.put(p, :tags, ["Renew"])))
      accepted(command(t, "crm.set_account_rating", Map.put(p, :rating, 5)))

      accepted(
        command(t, "crm.set_account_brief", %{company_id: id, expected_revision: 1, brief: "May"})
      )
    end

    saved = context(t, b)
    accepted(command(t, "crm.delete_company", %{company_id: a}))
    accepted(command(t, "crm.destroy_company", %{company_id: a}))
    assert %{failing: []} = Testing.drain()

    history =
      Repo.all(
        from e in Event,
          where: fragment("?->>'company_id' = ?", e.payload, ^a),
          order_by: e.position
      )

    for _ <- 1..2 do
      rebuild(t, b)
      assert context(t, a) == nil
      assert context(t, b) == saved

      assert Repo.all(
               from k in "ehos_contract_subject_keys",
                 where: k.subject_type == "company_account_context",
                 select: k.subject_id
             ) == [b]

      assert [
               _,
               %{brief: %EhosContract.Erased{}},
               %{tags: %EhosContract.Erased{}},
               %{rating: 5},
               %{brief: %EhosContract.Erased{}},
               _,
               _
             ] = Enum.map(history, &Consumer.decode!/1)
    end
  end

  defp context(t, id), do: row(query(t, "crm.find_account_context", %{company_id: id}))

  defp rebuild(t, id) do
    assert :ok = Subscription.rebuild(Repo, @key)
    assert context(t, id) == nil
    assert %{failing: []} = Testing.drain(only: [@key])
    assert Repo.get!(SubscriptionRecord, @key).status == "running"
  end
end

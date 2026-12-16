defmodule Crm.CustomValuesErasureTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  import Ecto.Query, only: [from: 2]
  alias Crm.Repo
  alias EhosContract.{Actor, Event, Subscription, SubscriptionRecord, Testing}

  for {kind, plural, action, subject} <- [
        {"person", "people", "add_person", :person},
        {"company", "companies", "add_company", :company_custom_values},
        {"opportunity", "opportunities", "create_opportunity", :opportunity_custom_values}
      ] do
    test "direct #{kind} erasure survives lifecycle commands and repeated rebuilds" do
      assert "crm_testgro241erase" <> suffix = Repo.config()[:database]
      assert suffix != ""
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
      Subscription.register!(Repo)
      k = unquote(kind)
      t = member("editor")
      key = k <> "_id"
      %{success: control} = Crm.DeclarationFixtures.requests("set_#{k}_custom_value", t)
      accepted(command(t, "crm.set_#{k}_custom_value", control))
      expected = snapshot(t, k, control)
      assert {[%{"status" => "set"}], [%{"status" => "set"}]} = expected

      erased =
        for state <- [:set, :cleared, :never] do
          id = create(t, "crm." <> unquote(action), %{}, key)
          p = Map.put(control, key, id)
          unless state == :never, do: accepted(command(t, "crm.set_#{k}_custom_value", p))
          if state == :cleared, do: accepted(command(t, "crm.clear_#{k}_custom_value", clear(p)))
          actor = Actor.reaction(:effect, :"erase_destroyed_#{unquote(subject)}")
          result = if state == :never, do: :no_data, else: :erased
          assert EhosContract.erase(unquote(subject), id, actor: actor) == {:ok, result}
          p
        end

      check = fn ->
        assert snapshot(t, k, control) == expected
        for p <- erased, do: assert_absent(t, k, unquote(subject), p)
      end

      check.()

      for action <- ~w(rebuild rebuild delete restore rebuild delete destroy rebuild) do
        if action == "rebuild" do
          for table <- tables(k) do
            name = "crm.#{unquote(plural)}:read_model:#{table}"
            assert :ok = Subscription.rebuild(Repo, name)
            assert %{failing: []} = Testing.drain(only: [name])
            assert Repo.get!(SubscriptionRecord, name).status == "running"
          end
        else
          for p <- erased do
            accepted(command(t, "crm.#{action}_#{k}", Map.take(p, [key])))
          end
        end

        check.()
      end
    end
  end

  defp tables(k), do: ["#{k}_custom_values", "#{k}_custom_value_changes"]
  defp clear(p), do: p |> Map.delete("value_json") |> Map.put("expected_revision", 1)

  defp snapshot(t, k, p) do
    key = k <> "_id"
    current = %{record_ids: p[key], field_id: p["field_id"]}
    history = %{key => p[key], "field_id" => p["field_id"], "cursor" => "start", "limit" => 100}

    {rows(query(t, "crm.list_#{k}_custom_values", current)),
     rows(query(t, "crm.#{k}_custom_value_history", history))}
  end

  defp assert_absent(t, k, subject, p) do
    id = p[k <> "_id"]
    assert snapshot(t, k, p) == {[], []}
    before = Repo.aggregate(Event, :count)

    for life <- [0, 2] do
      params = Map.put(p, "expected_lifecycle_revision", life)
      assert command(t, "crm.set_#{k}_custom_value", params).status == 422
      assert command(t, "crm.clear_#{k}_custom_value", clear(params)).status == 422
    end

    assert Repo.aggregate(Event, :count) == before
    for table <- tables(k), do: refute(Repo.exists?(from r in table, where: r.record_id == ^id))

    refute Repo.exists?(
             from r in "ehos_contract_subject_keys",
               where: r.subject_type == ^to_string(subject) and r.subject_id == ^id
           )
  end
end

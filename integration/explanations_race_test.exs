defmodule Crm.ExplanationsRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Ecto.Adapters.SQL.Sandbox
  alias Crm.Repo
  setup {Crm.Mocks, :setup_mocks}

  test "a committed withdrawal between position selection and evidence lookup cannot split an explanation" do
    assert "crm_testgro245race" <> suffix = Repo.config()[:database]
    assert suffix != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    EhosContract.Subscription.register!(Repo)
    assert Repo.aggregate("companies", :count) == 0
    t = member("reader")
    Crm.DeclarationFixtures.requests("find_company_abv", t)
    p = Crm.DeclarationFixtures.requests("withdraw_booking", t).success
    q = %{company_id: p.company_id, surface: "detail"}
    action = "crm.explain_company_abv"

    settings =
      {~U[2028-05-01 12:00:00.000000Z],
       [
         installation: "race",
         issuer: "one",
         redacted: true,
         keys: "one:" <> Base.encode64(:crypto.strong_rand_bytes(32))
       ]}

    Hammox.expect(Crm.Explanations.RuntimeMock, :settings, fn ->
      assert [["repeatable read"]] = Repo.query!("SHOW transaction_isolation").rows

      task =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn -> command(t, "crm.withdraw_booking", p) end)
        end)

      accepted(Task.await(task, 5000))
      settings
    end)

    assert %{"state" => "known", "reference" => ref} = first = row(query(t, action, q))
    Hammox.stub(Crm.Explanations.RuntimeMock, :settings, fn -> settings end)
    assert %{"state" => "unknown"} = row(query(t, action, q))
    replay = Map.put(q, :reference, ref)
    assert row(query(t, action, replay)) == first
    name = "crm.bookings:read_model:booking_register"
    assert :ok = EhosContract.Subscription.rebuild(Repo, name)
    assert %{failing: []} = EhosContract.Testing.drain(only: [name])
    assert row(query(t, action, replay)) == first

    for op <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{op}_opportunity", %{opportunity_id: p.opportunity_id}))

    assert row(query(t, action, replay)) == nil
    assert %{failure: 0} = Oban.drain_queue(queue: :events)
    assert :ok = EhosContract.Subscription.rebuild(Repo, name)
    assert %{failing: []} = EhosContract.Testing.drain(only: [name])
    assert row(query(t, action, replay)) == nil
  end
end

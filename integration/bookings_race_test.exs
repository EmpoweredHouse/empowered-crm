defmodule Crm.BookingsRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.{Subscription, Testing}

  setup do
    assert "crm_testgro72race" <> suffix = Repo.config()[:database]
    assert suffix != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    Subscription.register!(Repo)
    {:ok, t: member("race")}
  end

  for change <- [:restore, :destroy, :duplicate, :withdraw, :relink] do
    test "waiting order observes committed #{change}", %{t: t} do
      run_race(unquote(change), t)
    end
  end

  defp run_race(change, t) do
    p = Crm.DeclarationFixtures.requests("correct_booking", t).success
    q = Crm.DeclarationFixtures.requests("confirm_booking", t).success

    waiter = fn ->
      if change == :duplicate,
        do: command(t, "crm.confirm_booking", q),
        else: command(t, "crm.correct_booking", p)
    end

    {first, other} =
      race(waiter, fn ->
        case change do
          :duplicate ->
            command(t, "crm.confirm_booking", %{
              q
              | company_id: p.company_id,
                opportunity_id: p.opportunity_id
            })

          :withdraw ->
            command(
              t,
              "crm.withdraw_booking",
              Map.drop(%{p | reason: "cancelled"}, [
                :expected_prior_company_version,
                :expected_prior_opportunity_version,
                :effective_date,
                :lines_json
              ])
            )

          :relink ->
            command(t, "crm.edit_opportunity", %{
              company_id: q.company_id,
              opportunity_id: p.opportunity_id
            })

          _ ->
            accepted(command(t, "crm.delete_company", %{company_id: p.company_id}))
            command(t, "crm.#{change}_company", %{company_id: p.company_id})
        end
      end)

    accepted(first)
    assert other.status == 422
  end

  test "an erased current revision stays reserved through repeated replay", %{t: t} do
    p = Crm.DeclarationFixtures.requests("correct_booking", t).success
    accepted(command(t, "crm.correct_booking", p))
    current = Crm.Bookings.Register.head(p.booking_id)
    actor = EhosContract.Actor.reaction(:effect, :erase_destroyed_booking_evidence)

    assert {:ok, :erased} =
             EhosContract.erase(:booking_evidence, current.subject_id, actor: actor)

    for _ <- 1..2 do
      name = "crm.bookings:read_model:booking_register"
      assert :ok = Subscription.rebuild(Repo, name)
      assert %{failing: []} = Testing.drain(only: [name])
      assert %{revision: 2, sealed: nil} = Crm.Bookings.Register.head(p.booking_id)
      assert is_nil(row(query(t, "crm.find_booking", %{booking_id: p.booking_id})))
    end
  end

  test "a concurrent annual plan invalidates a reviewed missing pin", %{t: t} do
    p = Crm.DeclarationFixtures.requests("confirm_booking", t).success

    daily =
      hd(Jason.decode!(p.lines_json)["lines"])
      |> Map.merge(%{"basis" => "daily", "kind" => "ta_position", "benchmark_revision" => 0})

    p = %{p | lines_json: Jason.encode!(%{format: 1, lines: [daily]})}
    plan = Crm.DeclarationFixtures.requests("set_booking_day_benchmark", t).success

    {first, other} =
      race(fn -> command(t, "crm.confirm_booking", p) end, fn ->
        command(t, "crm.set_booking_day_benchmark", plan)
      end)

    accepted(first)

    assert Phoenix.ConnTest.json_response(other, 422) == %{
             "rejected" => "booking_benchmark_current"
           }
  end

  defp race(waiter, winner) do
    parent = self()

    {:ok, {first, task}} =
      Repo.transaction(fn ->
        :ok = EhosContract.Store.lock(Repo)

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
              send(parent, {:waiting, pid})
              waiter.()
            end)
          end)

        assert_receive {:waiting, pid}, 5000
        wait_for_lock(pid, System.monotonic_time(:millisecond) + 3000)
        {winner.(), task}
      end)

    {first, Task.await(task)}
  end

  defp wait_for_lock(pid, deadline) do
    assert System.monotonic_time(:millisecond) < deadline

    case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows do
      [[true]] -> :ok
      [[false]] -> wait_for_lock(pid, deadline)
    end
  end
end

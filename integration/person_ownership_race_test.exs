defmodule Crm.PersonOwnershipRaceTest do
  @moduledoc "Committed synthetic ownership decisions on independent PostgreSQL sessions."
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox

  @claim "crm.claim_person_ownership"
  @release "crm.release_person_ownership"

  setup do
    assert "crm_testgro74race" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    token = member("winner")
    person = create(token, "crm.add_person", %{}, "person_id")
    %{token: token, params: %{person_id: person}}
  end

  test "a waiting member cannot take a person claimed under the append lock", ctx do
    other = member("waiting")
    before_count = count()

    {winner, waiting} =
      race(
        fn -> command(other, @claim, ctx.params) end,
        fn -> command(ctx.token, @claim, ctx.params) end
      )

    accepted(winner)
    assert waiting.status == 422
    assert Jason.decode!(waiting.resp_body) == %{"rejected" => "only_an_unowned_person"}
    assert count() == before_count + 1
    assert owner(ctx) == "winner"
  end

  for {action, rule, expected} <- [
        {"crm.claim_person_ownership", "only_an_unowned_person", "winner"},
        {"crm.release_person_ownership", "only_the_person_owner", nil}
      ] do
    test "overlapping identical #{action} requests append once", ctx do
      action = unquote(action)
      if action == @release, do: accepted(command(ctx.token, @claim, ctx.params))
      key = Ecto.UUID.generate()
      submit = fn -> command(ctx.token, action, ctx.params, key) end
      before_count = count()
      {first, waiting} = race(submit, submit)
      accepted(first)
      duplicate = Map.replace!(Jason.decode!(first.resp_body), "duplicate", true)

      case waiting.status do
        200 -> assert Jason.decode!(waiting.resp_body) == duplicate
        422 -> assert Jason.decode!(waiting.resp_body) == %{"rejected" => unquote(rule)}
      end

      retry = submit.()
      accepted(retry)
      assert Jason.decode!(retry.resp_body) == duplicate
      assert count() == before_count + 1
      assert owner(ctx) == unquote(expected)
    end
  end

  test "rolling back a claim removes its event, row change and receipt", ctx do
    before_count = count()
    key = Ecto.UUID.generate()
    submit = fn -> command(ctx.token, @claim, ctx.params, key) end

    assert {:error, :abort} =
             Repo.transaction(fn ->
               accepted(submit.())
               assert owner(ctx) == "winner"
               assert count() == before_count + 1
               Repo.rollback(:abort)
             end)

    assert count() == before_count
    assert owner(ctx) == nil
    accepted(submit.())
    assert count() == before_count + 1
    assert owner(ctx) == "winner"
  end

  defp count, do: Repo.aggregate(EhosContract.Event, :count)

  defp owner(ctx),
    do: Map.fetch!(row(query(ctx.token, "crm.find_person_ownership", ctx.params)), "owner_id")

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

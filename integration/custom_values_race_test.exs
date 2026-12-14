defmodule Crm.CustomValuesRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.Event

  for kind <- ~w(company person opportunity), change <- [:edit, :archive, :restore] do
    test "waiting #{kind} set observes committed #{change}" do
      assert "crm_testgro241race" <> suffix = Repo.config()[:database]
      assert suffix != ""
      :ok = Sandbox.checkout(Repo, sandbox: false)
      check_race(unquote(kind), unquote(change))
    end
  end

  defp check_race(k, change) do
    t = member("race")
    action = "set_#{k}_custom_value"
    %{success: p} = Crm.DeclarationFixtures.requests(action, t)
    set = fn -> command(t, "crm." <> action, p) end
    target = Map.take(p, [k <> "_id"])

    before = Repo.aggregate(Event, :count)

    {first, other} =
      race(set, fn ->
        case change do
          :edit ->
            set.()

          :archive ->
            command(t, "crm.archive_custom_field", %{field_id: p["field_id"], expected_version: 1})

          :restore ->
            accepted(command(t, "crm.delete_" <> k, target))
            command(t, "crm.restore_" <> k, target)
        end
      end)

    accepted(first)

    assert Phoenix.ConnTest.json_response(other, 422)["rejected"] ==
             k <>
               if(change == :archive,
                 do: "_custom_field_available",
                 else: "_custom_value_revision_current"
               )

    assert Repo.aggregate(Event, :count) == before + if(change == :restore, do: 2, else: 1)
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

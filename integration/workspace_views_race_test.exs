defmodule Crm.WorkspaceViewsRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  @definition ~s|{"columns":["name"],"dir":"asc","filter":null,"sort":"name","version":1}|

  test "independent sessions cannot both advance revision one" do
    assert "crm_testgro91race" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    token = member("writer")

    id =
      create(
        token,
        "crm.publish_workspace_view",
        %{kind: "company", definition: @definition},
        "workspace_view_id"
      )

    params = %{workspace_view_id: id, expected_revision: 1}
    before = Repo.aggregate(EhosContract.Event, :count)

    {winner, waiting} =
      race(
        fn -> command(token, "crm.withdraw_workspace_view", params) end,
        fn ->
          command(
            token,
            "crm.revise_workspace_view",
            Map.put(params, :definition, String.replace(@definition, "asc", "desc"))
          )
        end
      )

    accepted(winner)
    assert waiting.status in [409, 422]
    assert Repo.aggregate(EhosContract.Event, :count) == before + 1

    assert %{"revision" => 2} =
             row(query(token, "crm.find_workspace_view", %{workspace_view_id: id}))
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

defmodule Crm.QualificationsRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.{Subscription, Testing}
  @key "crm.companies:read_model:company_qualifications"
  @tree "crm.industries:read_model:industry_directory"
  setup do
    assert "crm_testgro71race" <> suffix = Repo.config()[:database]
    assert suffix != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    Subscription.register!(Repo)
    t = member("anna")
    id = create(t, "crm.add_company", %{}, "company_id")
    {:ok, t: t, p: %{company_id: id, expected_revision: 0, expected_lifecycle_revision: 0}}
  end

  test "simultaneous field writes compare revisions after acquiring the append lock", %{
    t: t,
    p: p
  } do
    icp = fn -> command(t, "crm.set_company_icp", Map.put(p, :icp, false)) end

    employees = fn ->
      command(t, "crm.set_company_employee_count", Map.put(p, :employee_count, 0))
    end

    {winner, other} = race(icp, employees)
    accepted(winner)
    accepted(other)
    change = fn -> command(t, "crm.clear_company_icp", %{p | expected_revision: 1}) end
    {winner, other} = race(change, change)
    accepted(winner)

    assert Phoenix.ConnTest.json_response(other, 422) == %{
             "rejected" => "company_qualification_revision_current"
           }
  end

  test "archival committed ahead of assignment invalidates the reviewed tree", %{t: t} do
    p = Crm.DeclarationFixtures.requests("set_company_industry", t).success

    {winner, other} =
      race(fn -> command(t, "crm.set_company_industry", p) end, fn ->
        command(t, "crm.archive_industry", %{
          tree_id: "directory",
          expected_version: p.expected_tree_version,
          industry_id: p.industry_id
        })
      end)

    accepted(winner)

    assert Phoenix.ConnTest.json_response(other, 422) == %{
             "rejected" => "company_industry_tree_current"
           }
  end

  test "legacy and current histories rebuild without the tree and retain no destroyed rows", %{
    t: t,
    p: legacy
  } do
    p = Crm.DeclarationFixtures.requests("set_company_industry", t).success
    accepted(command(t, "crm.set_company_industry", p))

    accepted(
      command(t, "crm.set_company_icp", Map.put(Map.take(p, Map.keys(legacy)), :icp, false))
    )

    for op <- ["delete", "restore"],
        do: accepted(command(t, "crm.#{op}_company", %{company_id: p.company_id}))

    gone = create(t, "crm.add_company", %{}, "company_id")

    for op <- ["delete", "destroy"],
        do: accepted(command(t, "crm.#{op}_company", %{company_id: gone}))

    read = fn ->
      rows(
        query(t, "crm.list_company_qualifications", %{
          record_ids: Enum.join([legacy.company_id, p.company_id, gone], ",")
        })
      )
    end

    assert [
             %{
               "icp" => nil,
               "employee_count" => nil,
               "industry_id" => nil,
               "lifecycle_revision" => 0
             },
             %{"icp" => false, "lifecycle_revision" => 2, "industry_revision" => 1}
           ] = expected = read.()

    n = Repo.aggregate(EhosContract.Event, :count)
    :ok = Subscription.rebuild(Repo, @tree)
    assert Crm.Industries.Directory.current().industries == []

    for _ <- 1..2 do
      :ok = Subscription.rebuild(Repo, @key)
      assert [] == read.()

      assert [] ==
               rows(
                 query(t, "crm.page_companies", %{
                   filter: Jason.encode!(%{field: "icp", op: "unknown"})
                 })
               )

      assert %{failing: []} = Testing.drain(only: [@key])
      assert expected == read.()
      assert Crm.Industries.Directory.current().industries == []
    end

    assert Repo.aggregate(EhosContract.Event, :count) == n
    assert %{failing: []} = Testing.drain(only: [@tree])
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

defmodule Crm.AccountContextRaceTest do
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.{Event, Personal, Store}

  setup do
    assert "crm_testgro75race" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    t = member("race")
    id = create(t, "crm.add_company", %{}, "company_id")
    %{token: t, id: id, params: %{company_id: id, expected_revision: 0}}
  end

  for {field, changes} <- [
        {"brief", %{brief: "May"}},
        {"tags", %{tags: ["Retail"]}},
        {"rating", %{rating: 4}}
      ] do
    test "a waiting #{field} edit sees the committed revision", %{token: t, params: p} do
      input = Map.merge(p, unquote(Macro.escape(changes)))
      name = "crm.set_account_" <> unquote(field)
      edit = fn -> command(t, name, input) end
      before = Repo.aggregate(Event, :count)
      {first, other} = race(edit, edit)
      accepted(first)
      assert Jason.decode!(other.resp_body)["rejected"] == "current_account_field_revision"
      assert Repo.aggregate(Event, :count) == before + 1
    end
  end

  test "a waiting clear and an unrelated tags edit both commit", %{token: t, params: p} do
    {tags, clear} =
      race(fn -> command(t, "crm.clear_account_rating", p) end, fn ->
        command(t, "crm.set_account_tags", Map.put(p, :tags, ["Renew"]))
      end)

    accepted(tags)
    accepted(clear)

    assert %{"rating_revision" => 1, "tags_revision" => 1, "tags" => ["Renew"]} =
             row(query(t, "crm.find_account_context", %{company_id: p.company_id}))
  end

  test "an append lock timeout leaves a retryable erasure job and retry completes it", %{
    token: t,
    id: id,
    params: p
  } do
    accepted(command(t, "crm.set_account_brief", Map.put(p, :brief, "FailureCanary")))
    accepted(command(t, "crm.delete_company", %{company_id: id}))
    accepted(command(t, "crm.destroy_company", %{company_id: id}))

    jobs =
      Repo.all(Oban.Job)
      |> Enum.filter(&(&1.worker == "EhosContract.EffectJob" and &1.state == "available"))

    job =
      Enum.find(jobs, &String.ends_with?(&1.args["effect"], "erase_destroyed_account_context"))

    parent = self()

    holder =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            :ok = Store.lock(Repo)
            send(parent, :locked)
            assert_receive :release, 10000
          end)
        end)
      end)

    assert_receive :locked, 5000

    try do
      Repo.query!("SET lock_timeout = '150ms'")
      assert %{failure: 2} = Oban.drain_queue(queue: :events)
    after
      Repo.query!("RESET lock_timeout")
      send(holder.pid, :release)
      Task.await(holder)
    end

    failed = Repo.get!(Oban.Job, job.id)
    assert failed.state == "retryable"
    refute inspect(failed.errors) =~ "FailureCanary"
    assert MapSet.size(Personal.erased_among(Repo, [{:company_account_context, id}])) == 0
    for pending <- jobs, do: :ok = Oban.retry_job(pending.id)
    assert %{success: 2} = Oban.drain_queue(queue: :events)
    assert Repo.get!(Oban.Job, job.id).state == "completed"
    assert MapSet.size(Personal.erased_among(Repo, [{:company_account_context, id}])) == 1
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

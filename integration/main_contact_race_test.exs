defmodule Crm.MainContactRaceTest do
  @moduledoc "Committed synthetic events for independent PostgreSQL sessions."
  use ExUnit.Case, async: false
  import CrmWeb.ApiCase
  alias Crm.Repo
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    assert "crm_testgro73race" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    token = member("race")
    company = create(token, "crm.add_company", %{}, "company_id")
    person = create(token, "crm.add_person", %{company_id: company}, "person_id")
    %{token: token, company: company, person: person}
  end

  for action <- ["crm.select_main_contact", "crm.clear_main_contact"] do
    test "identical concurrent #{action} retries append once", ctx do
      action = unquote(action)
      params = prepare(ctx, action)
      key = Ecto.UUID.generate()
      submit = fn -> command(ctx.token, action, params, key) end
      before_count = Repo.aggregate(EhosContract.Event, :count)
      {first, waiting} = race(submit, submit)
      accepted(first)
      duplicate = Map.replace!(Jason.decode!(first.resp_body), "duplicate", true)
      retry = submit.()
      accepted(retry)
      assert Jason.decode!(retry.resp_body) == duplicate
      assert Repo.aggregate(EhosContract.Event, :count) == before_count + 1
      assert contact(ctx)["person_id"] == params[:person_id]
      assert_duplicate_or_stale(waiting, duplicate)
    end
  end

  test "a replacement beats an already waiting clear", ctx do
    select_person(ctx)
    clear = %{company_id: ctx.company, expected_revision: contact(ctx)["revision"]}
    other = create(ctx.token, "crm.add_person", %{company_id: ctx.company}, "person_id")
    compete(ctx, "crm.clear_main_contact", clear, fn -> select_person(%{ctx | person: other}) end)
    assert contact(ctx)["person_id"] == other
  end

  test "a selection beats a competing selection", ctx do
    other = create(ctx.token, "crm.add_person", %{company_id: ctx.company}, "person_id")

    compete(ctx, "crm.select_main_contact", selection(ctx), fn ->
      select_person(%{ctx | person: other})
    end)

    assert contact(ctx)["person_id"] == other
  end

  test "a round trip to another employer beats a pending selection", ctx do
    other = create(ctx.token, "crm.add_company", %{}, "company_id")

    compete(ctx, "crm.select_main_contact", selection(ctx), fn ->
      for company <- [other, ctx.company] do
        accepted(
          command(ctx.token, "crm.move_person_to_company", %{
            person_id: ctx.person,
            company_id: company
          })
        )
      end
    end)

    assert contact(ctx)["person_id"] == nil
  end

  test "an inline failure rolls back the move, event and selection together", ctx do
    select_person(ctx)
    before_row = contact(ctx)
    before_count = Repo.aggregate(EhosContract.Event, :count)
    actor = EhosContract.Actor.credential("race", ["crm.move_person_to_company"])

    assert_raise MatchError, fn ->
      Repo.transaction(fn ->
        :ok = Crm.Companies.MainContacts.reset()
        CrmWeb.ContractCall.command(actor, "crm.move_person_to_company", %{person_id: ctx.person})
      end)
    end

    assert Repo.aggregate(EhosContract.Event, :count) == before_count
    assert contact(ctx) == before_row

    assert row(query(ctx.token, "crm.find_person", %{person_id: ctx.person}))["company_id"] ==
             ctx.company
  end

  # EHOS checks the key before the supplier waits. A stale refusal skips its append check.
  defp assert_duplicate_or_stale(%{status: 422} = response, _duplicate),
    do:
      assert(Jason.decode!(response.resp_body)["rejected"] == "main_contact_revision_is_current")

  defp assert_duplicate_or_stale(%{status: 200} = response, duplicate),
    do: assert(Jason.decode!(response.resp_body) == duplicate)

  defp prepare(ctx, "crm.select_main_contact"), do: selection(ctx)

  defp prepare(ctx, "crm.clear_main_contact") do
    select_person(ctx)
    %{company_id: ctx.company, expected_revision: contact(ctx)["revision"]}
  end

  defp compete(ctx, action, params, winner) do
    {_, result} = race(fn -> command(ctx.token, action, params) end, winner)
    assert result.status == 422
    assert Jason.decode!(result.resp_body)["rejected"] == "main_contact_revision_is_current"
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

  defp contact(ctx),
    do: row(query(ctx.token, "crm.find_company_main_contact", %{company_id: ctx.company}))

  defp select_person(ctx),
    do: accepted(command(ctx.token, "crm.select_main_contact", selection(ctx)))

  defp selection(ctx) do
    row =
      row(
        query(ctx.token, "crm.find_company_main_contact", %{
          company_id: ctx.company,
          candidate_id: ctx.person
        })
      )

    %{company_id: ctx.company, person_id: ctx.person, expected_revision: row["revision"]}
  end
end

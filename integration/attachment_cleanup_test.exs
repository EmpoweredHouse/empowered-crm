defmodule Crm.Attachments.CleanupRaceTest do
  @moduledoc """
  Run on a disposable partition. Two PostgreSQL sessions commit synthetic claims
  to exercise both orders of attachment and destruction under the append lock.
  """
  use ExUnit.Case, async: false

  alias Crm.Attachments.{AttachmentsTable, FileStore}
  alias Crm.Repo
  alias CrmWeb.ContractCall
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.Actor

  setup do
    assert "crm_test" <> partition = Repo.config()[:database]
    assert partition != ""
    assert Repo.config()[:hostname] == "localhost"
    :ok = Sandbox.checkout(Repo, sandbox: false)
    actor = Actor.credential(Ecto.UUID.generate(), CrmWeb.LiveCase.member_capabilities())
    {:ok, receipt} = ContractCall.command(actor, "crm.add_company", %{name: "Example"})
    company = receipt.identity.company_id
    {:ok, _} = ContractCall.command(actor, "crm.delete_company", %{company_id: company})
    {:ok, owned} = FileStore.store("owned", nil)
    {:ok, meeting} = FileStore.store("meeting", nil)
    %{actor: actor, company: company, owned: owned, meeting: meeting}
  end

  test "destruction waits for an incoming claim and removes only the company's file", c do
    worker = competing(fn -> destroy(c) end)

    assert {:ok, meeting} =
             Repo.transaction(fn ->
               attach(c, :company_id, c.owned)
               meeting = attach(c, :calendar_event_id, c.meeting)
               release_and_wait(worker)
               meeting
             end)

    assert {:ok, _} = Task.await(worker)
    assert_cleanup(c, meeting)
  end

  test "a meeting attach waiting on destruction keeps its claim and bytes", c do
    attach(c, :company_id, c.owned)
    worker = competing(fn -> attach(c, :calendar_event_id, c.meeting) end)

    assert {:ok, :blocked} =
             Repo.transaction(fn ->
               assert {:ok, _} = destroy(c)
               release_and_wait(worker)
             end)

    assert_cleanup(c, Task.await(worker))
  end

  defp destroy(c),
    do: ContractCall.command(c.actor, "crm.destroy_company", %{company_id: c.company})

  defp attach(c, kind, file) do
    params = %{kind => c.company, file_id: file, name: "fixture"}
    {:ok, receipt} = ContractCall.command(c.actor, "crm.attach_file", params)
    receipt.identity.attachment_id
  end

  defp assert_cleanup(c, meeting) do
    refute FileStore.claimed?(c.owned)
    assert FileStore.bytes(c.owned) == nil
    assert AttachmentsTable.target(meeting) == {:ok, :calendar_event_id, c.company, :active}
    assert FileStore.bytes(c.meeting) == "meeting"
  end

  defp competing(run) do
    parent = self()

    Task.async(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        [[backend]] = Repo.query!("SELECT pg_backend_pid()").rows
        send(parent, {:ready, self(), backend})
        assert_receive :resume, 5000
        run.()
      end)
    end)
  end

  defp release_and_wait(%Task{pid: pid}) do
    assert_receive {:ready, ^pid, backend}, 5000
    send(pid, :resume)
    wait_for_lock(backend, System.monotonic_time(:millisecond) + 5000)
  end

  defp wait_for_lock(backend, deadline) do
    assert System.monotonic_time(:millisecond) < deadline

    case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [backend]).rows do
      [[true]] -> :blocked
      [[false]] -> wait_for_lock(backend, deadline)
    end
  end
end

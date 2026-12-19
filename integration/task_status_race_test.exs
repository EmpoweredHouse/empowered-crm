defmodule Crm.TaskStatusRaceTest do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias CrmWeb.ContractCall
  alias Crm.Repo

  test "two independent writers using the same displayed status can append only once" do
    assert String.ends_with?(Repo.config()[:database], "taskrace")

    Sandbox.unboxed_run(Repo, fn ->
      EhosContract.Subscription.register!(Repo)
      actor = EhosContract.Actor.credential("anna", CrmWeb.LiveCase.member_capabilities())
      {:ok, receipt} = ContractCall.command(actor, "crm.create_task", %{status: :todo})
      id = receipt.identity.task_id
      marker = hd(receipt.events).__meta__.id
      owner = self()

      writers =
        for {subject, status} <- [{"ben", :in_progress}, {"anna", :done}] do
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              member =
                EhosContract.Actor.credential(subject, CrmWeb.LiveCase.member_capabilities())

              send(owner, {:ready, self()})
              assert_receive :go, 5000

              ContractCall.command(member, "crm.change_task_status", %{
                task_id: id,
                status: status,
                expected_status_event_id: marker
              })
            end)
          end)
        end

      for writer <- writers do
        pid = writer.pid
        assert_receive {:ready, ^pid}, 5000
      end

      Enum.each(writers, &send(&1.pid, :go))

      assert [
               {:error, "The task status has changed. Review the current status and try again."},
               {:ok, _}
             ] =
               writers |> Task.await_many() |> Enum.sort()

      assert [_, %{type: "crm.tasks.status_changed"}] =
               EhosContract.Store.read_stream(Repo, EhosContract.Key.stream(:task, [id]))
    end)
  end
end

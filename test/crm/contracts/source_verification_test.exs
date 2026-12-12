defmodule Crm.Contracts.SourceVerificationTest do
  use Crm.DataCase

  alias Crm.Contracts.Accounts
  alias EhosContract.{Actor, Consumer, Erased, Key, Model, Store}

  test "only the channel's sync records its proof, sealed separately from connection history" do
    id = "connection-1"
    owner = "member-1"
    capabilities = Model.capabilities(Accounts)

    for {unit, module, actor, other, capability} <- [
          {:verified_mailbox, Accounts.Events.MailSourceVerified, :mail_sync, :calendar_sync,
           "crm.mail_source_verified"},
          {:verified_calendar, Accounts.Events.CalendarSourceVerified, :calendar_sync, :mail_sync,
           "crm.calendar_source_verified"}
        ] do
      event =
        struct!(module,
          connected_account_id: id,
          owner_id: owner,
          provider: :microsoft,
          issuer: "tenant-1",
          resource_id: "resource-1"
        )

      refute Map.has_key?(capabilities, capability)

      assert {:error, :not_declared} =
               EhosContract.record(Accounts, event, actor: Actor.system(other))

      assert {:ok, _} = EhosContract.record(Accounts, event, actor: Actor.system(actor))

      assert [row] = Store.read_stream(Repo, Key.stream(unit, [id]))
      assert %{"issuer" => %{"$eh" => "enc1"}, "resource_id" => %{"$eh" => "enc1"}} = row.payload
      assert row.actor == "system:#{actor}"
      assert %{Consumer.decode!(row) | __meta__: nil} == event
    end

    assert Store.read_stream(Repo, Key.stream(:connected_account, [id])) == []

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, owner, actor: Actor.system(:mail_sync))

    for unit <- [:verified_mailbox, :verified_calendar] do
      [row] = Store.read_stream(Repo, Key.stream(unit, [id]))
      erased = %Erased{subject: :workspace_member, id: owner}
      assert %{issuer: ^erased, resource_id: ^erased} = Consumer.decode!(row)
    end
  end
end

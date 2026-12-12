defmodule Crm.Accounts.RetainedHistoryTest do
  use CrmWeb.ApiCase

  alias Crm.Accounts.{ConnectedAccountsTable, ConnectionHistory, RetainedHistory}
  alias Crm.{ReadModels, Repo}
  alias EhosContract.{Actor, Key, Store}

  @grants ~w(crm.emails_of_record crm.meetings_of_record)

  setup do
    token = member("owner")

    %{
      token: token,
      id: connect(token),
      owner: Actor.credential("owner", @grants),
      peer: Actor.credential("peer", @grants)
    }
  end

  test "two cold reads at every prefix preserve sharing and local bounds", ctx do
    %{token: token, id: id, peer: peer, owner: owner} = ctx

    for {step, mail, calendar} <- [
          {:opened, :everything, :everything},
          {:subject, :subject, :everything},
          {:calendar, :subject, :metadata},
          {:metadata, :metadata, :metadata},
          {:closed, :metadata, :metadata}
        ] do
      change(token, id, step)
      events = stream(id)

      bounds = %{
        opened_at: hd(events).position,
        closed_at: if(step == :closed, do: List.last(events).position)
      }

      for {channel, level} <- [mail: mail, calendar: calendar], actor <- [owner, peer] do
        expected = Map.put(bounds, :visibility, if(actor == owner, do: :everything, else: level))

        for _ <- 1..2 do
          assert RetainedHistory.resolve([id, "missing", nil, " "], channel, actor) == %{
                   id => expected
                 }
        end
      end

      assert stream(id) == events
    end

    other = connect(token)

    assert %{^id => %{visibility: :metadata}, ^other => %{visibility: :everything}} =
             RetainedHistory.resolve([id, other], :mail, peer)

    for actor <- [
          nil,
          Actor.system(:mail_sync),
          Actor.credential("owner", []),
          Actor.credential("peer", ["crm.meetings_of_record"])
        ] do
      assert RetainedHistory.resolve([id], :mail, actor) == %{}
    end

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "owner", actor: Actor.system(:mail_sync))

    assert RetainedHistory.resolve([id, other], :mail, owner) == %{}
  end

  test "explicit settings survive closure independently", %{
    token: token,
    peer: peer,
    owner: owner
  } do
    for mail <- [:subject, :metadata, :share_everything],
        calendar <- [:share_everything, :metadata] do
      id = connect(token)
      change(token, id, :metadata)
      change(token, id, mail)

      accepted(
        command(token, "crm.configure_calendar", %{
          connected_account_id: id,
          visibility: calendar,
          contact_policy: "none",
          exclude_private_events: true
        })
      )

      for step <- [:opened, :closed] do
        change(token, id, step)

        for {channel, setting} <- [mail: mail, calendar: calendar] do
          level = if setting == :share_everything, do: :everything, else: setting
          assert RetainedHistory.resolve([id], channel, peer)[id].visibility == level
          assert RetainedHistory.resolve([id], channel, owner)[id].visibility == :everything
        end
      end
    end
  end

  test "a missing or contradictory active row never supplies a default", %{
    token: token,
    id: id,
    owner: owner
  } do
    table = ConnectedAccountsTable.table()
    row = ReadModels.get(table, id)
    ReadModels.put(table, %{row | mail_visibility: :metadata})
    assert RetainedHistory.resolve([id], :mail, owner) == %{}
    assert Map.has_key?(RetainedHistory.resolve([id], :calendar, owner), id)
    ReadModels.delete(table, id)
    assert RetainedHistory.resolve([id], :calendar, owner) == %{}
    change(token, id, :closed)
    assert Map.has_key?(RetainedHistory.resolve([id], :calendar, owner), id)
    ReadModels.put(table, row)
    assert RetainedHistory.resolve([id], :calendar, owner) == %{}
  end

  test "invalid history never restores wider settings", %{token: token, id: id} do
    change(token, id, :calendar)
    change(token, id, :closed)
    [first, setting, last] = stream(id)
    bad = put_in(setting.payload["visibility"], "subject")

    assert %{calendar: nil, mail: %{mail_visibility: :share_everything}} =
             ConnectionHistory.fold(id, [first, bad, last])

    assert %{calendar: %{calendar_visibility: :metadata}} =
             ConnectionHistory.fold(id, [
               first,
               bad,
               %{setting | stream_version: 3, position: last.position + 5}
             ])

    for events <- [
          [],
          [first, last],
          [first, setting, %{last | actor: "actor:other"}],
          [first, %{setting | contract: "crm.calendar"}],
          [first, %{setting | stream_id: "different"}],
          [first, %{setting | type: "crm.accounts.new_setting"}],
          [first, %{setting | schema_version: 2}],
          [first, %{setting | position: first.position}],
          [put_in(first.payload["handle"], nil)],
          [put_in(first.payload["owner_id"], " ")],
          [first, put_in(setting.payload["connected_account_id"], "other")],
          [first, %{first | stream_version: 2, position: setting.position}],
          [first, setting, last, %{setting | stream_version: 4, position: last.position + 1}]
        ] do
      assert ConnectionHistory.fold(id, events) == nil
    end

    assert %{provider: :imap_smtp_caldav} =
             ConnectionHistory.fold(id, [put_in(first.payload["provider"], "imap_smtp_caldav")])
  end

  test "many items cost one stream query per distinct connection and fixed batch reads", %{
    token: token,
    id: id,
    peer: peer
  } do
    ids = [id, connect(token)]
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.count/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)

    for size <- [1, 5000] do
      assert map_size(
               RetainedHistory.resolve(List.duplicate(ids, size) |> List.flatten(), :mail, peer)
             ) == 2

      # One authorization audit, one active batch, two streams, one erasure batch.
      assert drain(ref, 0) == 5
    end
  end

  def count(_, _, %{result: {:ok, _}}, {pid, ref}) when pid == self(), do: send(pid, ref)
  def count(_, _, _, _), do: :ok

  defp drain(ref, n) do
    receive do
      ^ref -> drain(ref, n + 1)
    after
      0 -> n
    end
  end

  defp stream(id), do: Store.read_stream(Repo, Key.stream(:connected_account, [id]), 0)

  defp connect(token),
    do:
      create(
        token,
        "crm.connect_account",
        %{provider: "google", handle: "owner@example.test"},
        "connected_account_id"
      )

  defp change(_, _, :opened), do: :ok

  defp change(token, id, :closed),
    do: accepted(command(token, "crm.disconnect_account", %{connected_account_id: id}))

  defp change(token, id, :calendar),
    do:
      accepted(
        command(token, "crm.configure_calendar", %{
          connected_account_id: id,
          visibility: "metadata",
          contact_policy: "none",
          exclude_private_events: true
        })
      )

  defp change(token, id, level),
    do:
      accepted(
        command(token, "crm.configure_mail", %{
          connected_account_id: id,
          visibility: level,
          contact_policy: "sent",
          exclude_non_professional_emails: true,
          exclude_group_emails: true
        })
      )
end

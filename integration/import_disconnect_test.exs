defmodule Crm.Import.DisconnectRaceTest do
  @moduledoc """
  Run explicitly on a disposable test partition. These tests commit synthetic
  account events so competing PostgreSQL sessions can observe the real order.
  """
  use ExUnit.Case, async: false

  alias Crm.Accounts.{Providers, Tokens}
  alias Crm.Import.{Job, Run, Sync}
  alias Crm.Repo
  alias CrmWeb.{AccountConnection, ContractCall}
  alias Ecto.Adapters.SQL.Sandbox
  alias EhosContract.Actor

  setup do
    assert "crm_test" <> partition = Repo.config()[:database]
    assert partition != ""
    :ok = Sandbox.checkout(Repo, sandbox: false)
    actor = Actor.credential(Ecto.UUID.generate(), CrmWeb.LiveCase.member_capabilities())

    {:ok, receipt} =
      ContractCall.command(actor, "crm.connect_account", %{
        provider: :google,
        handle: "race@example.test"
      })

    id = receipt.identity.connected_account_id

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        if Tokens.connected?(id), do: disconnect(actor, id)
      end)
    end)

    %{actor: actor, id: id}
  end

  for action <- [:refresh, :success, :failure, :restart, :next_page, :record] do
    @tag action: action
    test "disconnect wins while #{action} is in flight", %{
      actor: actor,
      id: account,
      action: action
    } do
      install(account, action)
      parent = self()

      worker =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Req.Test.stub(Providers, fn conn ->
              send(parent, {:paused, self(), backend()})
              assert_receive :resume, 5000
              respond(conn, action)
            end)

            Job.perform(%Oban.Job{
              args: %{"connected_account_id" => account, "kind" => "calendar"}
            })
          end)
        end)

      assert_receive {:paused, pid, backend}, 5000

      assert {:ok, :blocked} =
               Repo.transaction(fn ->
                 disconnect(actor, account)
                 send(pid, :resume)
                 wait_for_lock(backend, System.monotonic_time(:millisecond) + 3000)
               end)

      assert Task.await(worker) == :ok
      assert_closed(account)
    end
  end

  test "disconnect waiting behind a winning cursor update removes that update", %{
    actor: actor,
    id: id
  } do
    install(id, :success)
    {:ok, run} = Run.start(id, :calendar)
    parent = self()

    {:ok, task} =
      Repo.transaction(fn ->
        assert {:ok, :saved} = Sync.done(run, "winning cursor")

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              send(parent, {:competing, backend()})
              disconnect(actor, id)
            end)
          end)

        assert_receive {:competing, backend}, 5000
        :blocked = wait_for_lock(backend, System.monotonic_time(:millisecond) + 3000)
        task
      end)

    Task.await(task)
    assert_closed(id)
  end

  for operation <- [:disconnect, :reauthorize] do
    @tag operation: operation
    test "a pending OAuth completion loses to #{operation}", %{
      actor: actor,
      id: id,
      operation: operation
    } do
      install(id, :success)
      {:ok, pending} = AccountConnection.begin_oauth(actor, :google)
      parent = self()

      worker =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Req.Test.stub(Providers, fn conn ->
              case conn.host do
                "oauth2.googleapis.com" ->
                  Req.Test.json(conn, %{"access_token" => "stale"})

                "www.googleapis.com" ->
                  send(parent, {:paused, self(), backend()})
                  assert_receive :resume, 5000
                  Req.Test.json(conn, %{"email" => "race@example.test"})
              end
            end)

            AccountConnection.complete(
              actor,
              :google,
              "code",
              Map.put(pending, "verifier", "fixture"),
              "https://example.test/callback"
            )
          end)
        end)

      assert_receive {:paused, pid, backend}, 5000

      {:ok, :blocked} =
        Repo.transaction(fn ->
          case operation do
            :disconnect ->
              disconnect(actor, id)

            :reauthorize ->
              Tokens.put(id, :google, %{
                access_token: "winner",
                expires_at: DateTime.add(DateTime.utc_now(), 3600)
              })
          end

          send(pid, :resume)
          wait_for_lock(backend, System.monotonic_time(:millisecond) + 3000)
        end)

      assert Task.await(worker) == {:error, :stale_connection}

      if operation == :reauthorize do
        assert {:ok, "winner"} = Tokens.access_token(id)
        disconnect(actor, id)
      end

      assert_closed(id)

      assert {:ok, []} =
               ContractCall.query(actor, "crm.connected_accounts_of_member", %{
                 owner_id: actor.subject
               })
    end
  end

  defp backend do
    [[id]] = Repo.query!("SELECT pg_backend_pid()").rows
    id
  end

  defp wait_for_lock(backend, deadline) do
    assert System.monotonic_time(:millisecond) < deadline

    case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [backend]).rows do
      [[true]] -> :blocked
      [[false]] -> wait_for_lock(backend, deadline)
    end
  end

  defp install(id, action) do
    seconds = if action == :refresh, do: 0, else: 3600

    :ok =
      Tokens.put(id, :google, %{
        access_token: "fixture",
        refresh_token: "fixture",
        expires_at: DateTime.add(DateTime.utc_now(), seconds)
      })

    {:ok, run} = Run.start(id, :calendar)
    {:ok, :saved} = Sync.done(run, "previous")
  end

  defp respond(conn, :refresh), do: Req.Test.json(conn, %{"access_token" => "stale"})
  defp respond(conn, :failure), do: Plug.Conn.send_resp(conn, 500, "")
  defp respond(conn, :restart), do: Plug.Conn.send_resp(conn, 410, "")
  defp respond(conn, :next_page), do: Req.Test.json(conn, %{"nextPageToken" => "2"})
  defp respond(conn, :success), do: Req.Test.json(conn, %{"nextSyncToken" => "next"})

  defp respond(conn, :record),
    do:
      Req.Test.json(conn, %{
        "items" => [
          %{
            "id" => "late",
            "summary" => "late",
            "organizer" => %{"email" => "late@example.test"},
            "start" => %{"dateTime" => "2026-11-05T15:00:00Z"},
            "end" => %{"dateTime" => "2026-11-05T15:30:00Z"}
          }
        ],
        "nextSyncToken" => "next"
      })

  defp disconnect(actor, id),
    do:
      assert(
        {:ok, _} =
          ContractCall.command(actor, "crm.disconnect_account", %{connected_account_id: id})
      )

  defp assert_closed(id) do
    refute Tokens.connected?(id)
    assert Sync.status(id) == %{}

    assert EhosContract.Store.read_stream(
             Repo,
             EhosContract.Key.stream(:calendar_event, [Crm.Import.Ids.of("meeting", id, "late")]),
             0
           ) == []
  end
end

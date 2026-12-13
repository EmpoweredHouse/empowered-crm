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

  test "a competing claim fences a waiting completion at the same cursor", %{id: id} do
    install(id, :success)
    {:ok, first} = Run.begin_attempt(id, :calendar)
    parent = self()

    {:ok, {second, task}} =
      Repo.transaction(fn ->
        {:ok, second} = Run.begin_attempt(id, :calendar)

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              send(parent, {:finishing, backend()})
              Sync.finish(first, "stale")
            end)
          end)

        assert_receive {:finishing, backend}, 5000
        :blocked = wait_for_lock(backend, System.monotonic_time(:millisecond) + 3000)
        {second, task}
      end)

    assert {:error, :not_connected} = Task.await(task)
    assert "previous" == Sync.cursor(id, :calendar)
    assert {:ok, :saved} = Sync.finish(second, "winner")
    assert "winner" == Sync.cursor(id, :calendar)
    stream = fn run -> EhosContract.Key.stream(:calendar_import_attempt, [run.attempt]) end
    assert [] == EhosContract.Store.read_stream(Repo, stream.(first))

    assert [%{type: "crm.import_evidence.calendar_import_completed"}] =
             EhosContract.Store.read_stream(Repo, stream.(second))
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
      {:ok, pending} = AccountConnection.begin_oauth(actor, :google, %{"reauthorize" => id})
      parent = self()

      worker =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Req.Test.stub(Providers, fn conn ->
              case conn.request_path do
                "/token" ->
                  Req.Test.json(conn, %{"access_token" => "stale"})

                "/oauth2/v3/userinfo" ->
                  Req.Test.json(conn, %{
                    "email" => "race@example.test",
                    "sub" => "source",
                    "email_verified" => true
                  })

                "/gmail/v1/users/me/profile" ->
                  Req.Test.json(conn, %{"emailAddress" => "race@example.test"})

                "/calendar/v3/users/me/calendarList/primary" ->
                  send(parent, {:paused, self(), backend()})
                  assert_receive :resume, 5000

                  Req.Test.json(conn, %{
                    "id" => "primary-fixture",
                    "primary" => true,
                    "accessRole" => "owner"
                  })
              end
            end)

            AccountConnection.complete(
              actor,
              :google,
              "code",
              pending,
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

  for outcome <- [:install, :refuse] do
    @tag outcome: outcome
    test "manual and scheduled imports cannot race initial sharing before #{outcome}", %{
      actor: actor,
      id: id,
      outcome: outcome
    } do
      choices = %{"target" => id, "mail" => "subject", "calendar" => "metadata"}
      {:ok, pending} = AccountConnection.begin_oauth(actor, :google, choices)
      if outcome == :refuse, do: reserve_calendar_key(actor, id, pending)
      assert {:error, :not_connected} = AccountConnection.sync(actor, id)
      parent = self()
      handler = make_ref()
      on_exit(fn -> :telemetry.detach(handler) end)

      worker =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            stub_oauth()
            # Hold the last successful projection write open before installing credentials.
            pause_at = if outcome == :install, do: 2, else: 1

            :ok =
              :telemetry.attach(
                handler,
                [:crm, :repo, :query],
                &__MODULE__.pause_write/4,
                {self(), parent, pause_at}
              )

            AccountConnection.complete(
              actor,
              :google,
              "code",
              pending,
              "https://example.test/callback"
            )
          end)
        end)

      assert_receive {:projected, pid}, 5000
      refute Tokens.connected?(id)
      assert :ok = Crm.Import.Scheduler.perform(%Oban.Job{})

      for kind <- ~w(mail calendar) do
        assert :ok = Job.perform(%Oban.Job{args: %{"connected_account_id" => id, "kind" => kind}})
      end

      assert Sync.status(id) == %{}

      assert {:ok, %{mail_visibility: :share_everything, calendar_visibility: :share_everything}} =
               Crm.Accounts.Active.fetch(id)

      manual =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:manual, backend()})
            AccountConnection.sync(actor, id)
          end)
        end)

      assert_receive {:manual, backend}, 5000
      wait_until_blocked(backend, System.monotonic_time(:millisecond) + 3000)
      send(pid, :resume)

      if outcome == :refuse do
        assert {:error, :stale_connection} = Task.await(worker)
        assert {:error, :not_connected} = Task.await(manual)
        refute Tokens.connected?(id)

        assert {:ok,
                %{mail_visibility: :share_everything, calendar_visibility: :share_everything}} =
                 Crm.Accounts.Active.fetch(id)

        assert Sync.status(id) == %{}
        stub_oauth()
        {:ok, retry} = AccountConnection.begin_oauth(actor, :google, choices)

        assert {:ok, :queued} =
                 AccountConnection.complete(
                   actor,
                   :google,
                   "retry",
                   retry,
                   "https://example.test/callback"
                 )
      else
        assert {:ok, :queued} = Task.await(worker)
        assert {:ok, :queued} = Task.await(manual)
      end

      assert {:ok, %{mail_visibility: :subject, calendar_visibility: :metadata}} =
               Crm.Accounts.Active.fetch(id)

      assert Tokens.connected?(id)
      disconnect(actor, id)
    end
  end

  @doc false
  @spec pause_write(list(), map(), map(), tuple()) :: :ok
  def pause_write(_, _, %{query: query}, {pid, parent, pause_at}) when pid == self() do
    if String.starts_with?(query, "INSERT INTO \"connected_accounts\"") do
      count = Process.get(:projection_count, 0) + 1
      Process.put(:projection_count, count)

      if count == pause_at do
        send(parent, {:projected, self()})
        assert_receive :resume, 8000
      end
    end

    :ok
  end

  def pause_write(_, _, _, _), do: :ok

  defp wait_until_blocked(backend, deadline) do
    assert System.monotonic_time(:millisecond) < deadline

    case Repo.query!("SELECT cardinality(pg_blocking_pids($1)) > 0", [backend]).rows do
      [[true]] -> :blocked
      [[false]] -> wait_until_blocked(backend, deadline)
    end
  end

  defp stub_oauth, do: Crm.ProviderFixture.stub("race@example.test", "source")

  defp reserve_calendar_key(actor, id, pending) do
    key = pending["keys"]["crm.configure_calendar"]

    assert {:ok, _} =
             ContractCall.command(
               actor,
               "crm.configure_calendar",
               %{
                 connected_account_id: id,
                 visibility: :share_everything,
                 contact_policy: :as_participant_and_organizer,
                 exclude_private_events: false
               },
               key
             )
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
    :ok = Crm.ProviderFixture.bind(id, :google)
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

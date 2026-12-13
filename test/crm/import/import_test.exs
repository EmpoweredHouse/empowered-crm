defmodule Crm.Import.ImportTest do
  use Crm.DataCase, async: false
  use Oban.Testing, repo: Crm.Repo

  import Ecto.Query

  alias Crm.Accounts.Tokens
  alias Crm.Import.{Eligibility, Job, Run, Sync}
  alias CrmWeb.ContractCall
  alias EhosContract.Actor

  @tim Actor.credential("member-tim", CrmWeb.LiveCase.member_capabilities())

  defp account(provider) do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.connect_account", %{
        provider: provider,
        handle: "tim@apple.dev"
      })

    id = receipt.identity.connected_account_id

    :ok = Crm.ProviderFixture.bind(id, provider)

    :ok =
      Tokens.put(id, provider, %{
        refresh_token: "refresh",
        access_token: "access",
        expires_at: DateTime.add(DateTime.utc_now(), 3600)
      })

    id
  end

  defp person(email) do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.add_person", %{emails: %{primary_email: email}})

    receipt.identity.person_id
  end

  defp gmail(message_ids, messages) do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/gmail/v1/users/me/profile" ->
          Req.Test.json(conn, %{"historyId" => "100"})

        "/gmail/v1/users/me/messages" ->
          Req.Test.json(conn, %{"messages" => Enum.map(message_ids, &%{"id" => &1})})

        "/gmail/v1/users/me/history" ->
          Req.Test.json(conn, %{"historyId" => "101", "history" => []})

        "/gmail/v1/users/me/messages/" <> id ->
          Req.Test.json(conn, Map.fetch!(messages, id))
      end
    end)
  end

  defp gmail_message(id, from, to, opts \\ []) do
    headers =
      [
        %{"name" => "From", "value" => from},
        %{"name" => "To", "value" => to},
        %{"name" => "Subject", "value" => opts[:subject] || "Renewal"},
        %{"name" => "Message-ID", "value" => "<#{id}@mail>"}
      ] ++ List.wrap(opts[:headers])

    %{
      "id" => id,
      "threadId" => "thread-" <> id,
      "internalDate" => "1790000000000",
      "labelIds" => opts[:labels] || ["INBOX"],
      "snippet" => "Hi",
      "payload" => %{
        "mimeType" => "multipart/alternative",
        "headers" => headers,
        "parts" => [
          %{
            "mimeType" => "text/plain",
            "body" => %{"data" => Base.url_encode64("Hello Tim", padding: false)}
          }
        ]
      }
    }
  end

  defp emails(record_id) do
    {:ok, rows} = ContractCall.query(@tim, "crm.emails_of_record", %{record_id: record_id})
    rows
  end

  test "a Gmail import records the emails, matched to people, once", _ do
    brian = person("brian@airbnb.com")
    id = account(:google)

    gmail(["m1", "m2"], %{
      "m1" => gmail_message("m1", ~s("Brian" <Brian@airbnb.com>), "tim@apple.dev"),
      "m2" =>
        gmail_message("m2", "tim@apple.dev", "brian@airbnb.com",
          subject: "Re: Renewal",
          labels: ["SENT"]
        )
    })

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})

    assert [
             %{subject: "Re: Renewal", direction: :outgoing},
             %{subject: "Renewal", direction: :incoming, text: "Hello Tim"}
           ] =
             emails(brian) |> Enum.sort_by(& &1.subject)

    assert %{failing: []} = EhosContract.Testing.drain()
    assert Repo.aggregate("import_eligibility", :count) == 2
    assert [at] = Eligibility.dates(:person, brian, @tim)
    assert DateTime.to_unix(at) == 1_790_000_000
    assert [] == Eligibility.dates(:person, brian, Actor.credential("member-tim", []))

    # The next run goes on from the history id, and the same messages again record nothing.
    gmail(["m1", "m2"], %{"m1" => gmail_message("m1", "brian@airbnb.com", "tim@apple.dev")})
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    assert Crm.Import.Sync.cursor(id, :mail) == "101"
    assert length(emails(brian)) == 2
  end

  test "a mailbox whose history is too old to go on from is imported again at once", _ do
    brian = person("brian@airbnb.com")
    id = account(:google)
    advance(id, :mail, "1")

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/gmail/v1/users/me/history" ->
          Plug.Conn.send_resp(conn, 404, "")

        "/gmail/v1/users/me/profile" ->
          Req.Test.json(conn, %{"historyId" => "100"})

        "/gmail/v1/users/me/messages" ->
          Req.Test.json(conn, %{"messages" => [%{"id" => "m1"}]})

        "/gmail/v1/users/me/messages/m1" ->
          Req.Test.json(conn, gmail_message("m1", "brian@airbnb.com", "tim@apple.dev"))
      end
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    assert [_email] = emails(brian)
    assert Crm.Import.Sync.cursor(id, :mail) == "100"

    assert 1 ==
             Repo.aggregate(
               from(e in EhosContract.Event,
                 where: e.type == "crm.import_evidence.mail_import_completed"
               ),
               :count
             )
  end

  test "drafts, blocked senders and group addresses are not imported", _ do
    brian = person("brian@airbnb.com")
    id = account(:google)
    {:ok, _} = ContractCall.command(@tim, "crm.block_handle", %{handle: "@spam.example"})

    gmail(["d", "s", "n", "ok"], %{
      "d" => gmail_message("d", "tim@apple.dev", "brian@airbnb.com", labels: ["DRAFT"]),
      "s" => gmail_message("s", "x@mail.spam.example", "brian@airbnb.com"),
      "n" => gmail_message("n", "noreply@airbnb.com", "tim@apple.dev"),
      "ok" => gmail_message("ok", "brian@airbnb.com", "tim@apple.dev")
    })

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    assert [%{message_id: _}] = emails(brian)
  end

  test "a person is matched by an additional email too, in any case", _ do
    {:ok, receipt} =
      ContractCall.command(@tim, "crm.add_person", %{
        emails: %{
          primary_email: "brian@airbnb.com",
          additional_emails: ["Brian.Chesky@Airbnb.org"]
        }
      })

    brian = receipt.identity.person_id
    id = account(:google)
    gmail(["m1"], %{"m1" => gmail_message("m1", "brian.chesky@airbnb.org", "tim@apple.dev")})

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    assert [_] = emails(brian)
  end

  test "a failed run keeps its place and says why, by kind alone", _ do
    id = account(:google)
    Req.Test.stub(Crm.Accounts.Providers, &Plug.Conn.send_resp(&1, 500, "secret detail"))

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    assert %{mail: %{failure: "http", failures: 1}} = Crm.Import.Sync.status(id)
  end

  test "an expired access token is renewed with the refresh token", _ do
    id = account(:google)

    :ok =
      Tokens.put(id, :google, %{
        refresh_token: "refresh",
        access_token: "old",
        expires_at: DateTime.utc_now()
      })

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.host do
        "oauth2.googleapis.com" ->
          Req.Test.json(conn, %{"access_token" => "new", "expires_in" => 3600})
      end
    end)

    assert {:ok, "new"} = Tokens.access_token(id)
    assert {:ok, "new"} = Tokens.access_token(id)
  end

  test "calendar retries from its cursor when mail wins a shared token refresh" do
    id = account(:google)
    advance(id, :calendar, "calendar-start")

    :ok =
      Tokens.put(id, :google, %{
        refresh_token: "refresh",
        access_token: "old",
        expires_at: DateTime.utc_now()
      })

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      assert conn.host == "oauth2.googleapis.com"

      Req.Test.stub(Crm.Accounts.Providers, fn mail ->
        case mail.request_path do
          "/token" -> Req.Test.json(mail, %{"access_token" => "winner", "expires_in" => 3600})
          "/gmail/v1/users/me/profile" -> Req.Test.json(mail, %{"historyId" => "100"})
          "/gmail/v1/users/me/messages" -> Req.Test.json(mail, %{"messages" => []})
        end
      end)

      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
      Req.Test.json(conn, %{"access_token" => "stale", "expires_in" => 3600})
    end)

    job = %{connected_account_id: id, kind: "calendar"}
    assert {:snooze, 1} = perform_job(Job, job)
    assert Crm.Import.Sync.cursor(id, :mail) == "100"
    assert Crm.Import.Sync.cursor(id, :calendar) == "calendar-start"

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer winner"]
      assert Plug.Conn.fetch_query_params(conn).query_params["syncToken"] == "calendar-start"
      Req.Test.json(conn, %{"items" => [], "nextSyncToken" => "calendar-end"})
    end)

    assert :ok = perform_job(Job, job)
    assert Crm.Import.Sync.cursor(id, :calendar) == "calendar-end"
  end

  defp google_calendar(items) do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      "/calendar/v3/calendars/primary/events" = conn.request_path
      Req.Test.json(conn, %{"items" => items, "nextSyncToken" => "sync-1"})
    end)
  end

  defp google_event(overrides) do
    Map.merge(
      %{
        "id" => "e1",
        "status" => "confirmed",
        "summary" => "Renewal call",
        "start" => %{"dateTime" => "2026-11-05T15:00:00Z"},
        "end" => %{"dateTime" => "2026-11-05T15:30:00Z"},
        "organizer" => %{"email" => "tim@apple.dev"},
        "attendees" => [%{"email" => "brian@airbnb.com", "responseStatus" => "accepted"}]
      },
      overrides
    )
  end

  defp meetings(record_id) do
    {:ok, rows} = ContractCall.query(@tim, "crm.meetings_of_record", %{record_id: record_id})
    rows
  end

  test "a Google calendar import records a meeting, then its change and its cancellation", _ do
    brian = person("brian@airbnb.com")
    id = account(:google)

    google_calendar([google_event(%{})])
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert [%{title: "Renewal call"}] = meetings(brian)

    google_calendar([google_event(%{"summary" => "Renewal, moved"})])
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert [%{title: "Renewal, moved"}] = meetings(brian)

    google_calendar([google_event(%{"status" => "cancelled"})])
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert [] = meetings(brian)
  end

  test "a meeting moved back to a time it had before is recorded there", _ do
    brian = person("brian@airbnb.com")
    id = account(:google)

    for title <- ["Kick-off", "Moved", "Kick-off", "Moved"] do
      google_calendar([google_event(%{"summary" => title})])
      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
      assert [%{title: ^title}] = meetings(brian)
    end
  end

  test "a meeting a run sees again as it was is not recorded as changed", _ do
    person("brian@airbnb.com")
    id = account(:google)

    for _run <- 1..2 do
      google_calendar([google_event(%{})])
      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    end

    changes =
      from(e in "ehos_contract_events", where: e.type == "crm.calendar.meeting_changed")
      |> Crm.Repo.aggregate(:count)

    assert changes == 0
  end

  test "private meetings are left out when the account says so", _ do
    brian = person("brian@airbnb.com")
    id = account(:google)

    {:ok, _} =
      ContractCall.command(@tim, "crm.configure_calendar", %{
        connected_account_id: id,
        visibility: :share_everything,
        contact_policy: :none,
        exclude_private_events: true
      })

    google_calendar([google_event(%{"visibility" => "private"})])
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert [] = meetings(brian)
  end

  test "an Outlook mailbox and calendar are imported through Microsoft Graph", _ do
    brian = person("brian@airbnb.com")
    id = account(:microsoft)

    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/v1.0/me/mailFolders/inbox/messages/delta" ->
          Req.Test.json(conn, %{
            "value" => [
              %{
                "id" => "o1",
                "conversationId" => "c1",
                "internetMessageId" => "<o1@mail>",
                "subject" => "Renewal",
                "from" => %{
                  "emailAddress" => %{"address" => "Brian@airbnb.com", "name" => "Brian"}
                },
                "toRecipients" => [%{"emailAddress" => %{"address" => "tim@apple.dev"}}],
                "receivedDateTime" => "2026-10-01T09:00:00Z",
                "body" => %{"content" => "Hello"}
              },
              %{"id" => "gone", "@removed" => %{"reason" => "deleted"}}
            ],
            "@odata.deltaLink" =>
              "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?token=1"
          })

        "/v1.0/me/mailFolders/sentitems/messages/delta" ->
          Req.Test.json(conn, %{
            "value" => [],
            "@odata.deltaLink" => "https://graph.microsoft.com/sent?token=1"
          })

        "/v1.0/me/calendarView/delta" ->
          Req.Test.json(conn, %{
            "value" => [
              %{
                "id" => "ev1",
                "subject" => "Renewal call",
                "start" => %{"dateTime" => "2026-11-05T15:00:00.0000000", "timeZone" => "UTC"},
                "end" => %{"dateTime" => "2026-11-05T15:30:00.0000000", "timeZone" => "UTC"},
                "organizer" => %{"emailAddress" => %{"address" => "tim@apple.dev"}},
                "attendees" => [
                  %{
                    "emailAddress" => %{"address" => "brian@airbnb.com"},
                    "status" => %{"response" => "accepted"}
                  }
                ]
              }
            ],
            "@odata.deltaLink" => "https://graph.microsoft.com/v1.0/me/calendarView/delta?token=1"
          })
      end
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert [%{subject: "Renewal"}] = emails(brian)
    assert [%{title: "Renewal call", starts_at: starts_at}] = meetings(brian)
    assert DateTime.compare(starts_at, ~U[2026-11-05 15:00:00Z]) == :eq
    drain_evidence()
    assert [incoming, meeting] = Eligibility.dates(:person, brian, @tim)
    assert DateTime.compare(incoming, ~U[2026-10-01 09:00:00Z]) == :eq
    assert DateTime.compare(meeting, ~U[2026-11-05 15:30:00Z]) == :eq

    assert %{
             "inbox" =>
               "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?token=1"
           } = Jason.decode!(Crm.Import.Sync.cursor(id, :mail))
  end

  test "a disconnected account's tokens are deleted, and its import has nothing to run", _ do
    id = account(:google)
    {:ok, _} = ContractCall.command(@tim, "crm.disconnect_account", %{connected_account_id: id})

    refute Tokens.connected?(id)
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
  end

  test "a refresh response cannot resurrect a disconnected account or replace later credentials" do
    for action <- [:disconnect, :replace] do
      id = account(:google)

      :ok =
        Tokens.put(id, :google, %{
          access_token: "expired",
          refresh_token: "old",
          expires_at: DateTime.utc_now()
        })

      Req.Test.stub(Crm.Accounts.Providers, fn conn ->
        case action do
          :disconnect -> disconnect(id)
          :replace -> replace(id)
        end

        Req.Test.json(conn, %{"access_token" => "stale"})
      end)

      assert {:error, :not_connected} = Tokens.access_token(id)

      if action == :disconnect do
        assert_closed(id)
      else
        assert {:ok, "replacement"} = Tokens.access_token(id)
      end
    end
  end

  test "disconnect during a page prevents further requests, cursor restart, success and failure" do
    for response <- [:next, :expired, :error, :empty] do
      id = account(:google)
      advance(id, :mail, "1")

      Req.Test.stub(Crm.Accounts.Providers, fn conn ->
        assert conn.request_path == "/gmail/v1/users/me/history"
        refute conn.params["pageToken"]
        disconnect(id)

        case response do
          :next -> Req.Test.json(conn, %{"nextPageToken" => "2", "historyId" => "2"})
          :expired -> Plug.Conn.send_resp(conn, 410, "")
          :error -> Plug.Conn.send_resp(conn, 500, "")
          :empty -> Req.Test.json(conn, %{"historyId" => "2"})
        end
      end)

      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
      assert_closed(id)
    end

    other = account(:google)
    gmail([], %{})
    assert :ok = perform_job(Job, %{connected_account_id: other, kind: "mail"})
    assert Crm.Import.Sync.cursor(other, :mail) == "100"
  end

  test "changes and cancellations from a disconnected calendar cannot overwrite committed meetings" do
    brian = person("brian@airbnb.com")

    for patch <- [%{"summary" => "late"}, %{"status" => "cancelled"}] do
      id = account(:google)
      google_calendar([google_event(%{})])
      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
      before = meetings(brian)

      Req.Test.stub(Crm.Accounts.Providers, fn conn ->
        disconnect(id)
        Req.Test.json(conn, %{"items" => [google_event(patch)], "nextSyncToken" => "late"})
      end)

      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
      assert_closed(id)
      assert meetings(brian) == before
    end
  end

  test "a stale calendar response loses to newer credentials, cursor or erasure" do
    brian = person("brian@airbnb.com")

    for action <- [:replace, :cursor, :erase] do
      id = account(:google)

      Req.Test.stub(Crm.Accounts.Providers, fn conn ->
        case action do
          :replace ->
            replace(id)

          :cursor ->
            advance(id, :calendar, "newer")

          :erase ->
            EhosContract.erase(:workspace_member, "member-tim",
              actor: Actor.system(:calendar_sync)
            )
        end

        Req.Test.json(conn, %{"items" => [google_event(%{})], "nextSyncToken" => "late"})
      end)

      outcome = if action == :replace, do: {:snooze, 1}, else: :ok
      assert ^outcome = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
      assert meetings(brian) == []
      expected = if action == :cursor, do: "newer"
      assert Crm.Import.Sync.cursor(id, :calendar) == expected
    end
  end

  test "manual and scheduled imports require a live account with matching tokens" do
    id = account(:google)
    other = account(:microsoft)
    actor = Actor.credential("other", CrmWeb.LiveCase.member_capabilities())
    assert {:error, :not_connected} = CrmWeb.AccountConnection.sync(actor, id)
    denied = Actor.credential("member-tim", [])
    assert {:error, :not_connected} = CrmWeb.AccountConnection.sync(denied, id)
    refute_enqueued(worker: Job, args: %{connected_account_id: id, kind: "mail"})
    assert {:ok, :queued} = CrmWeb.AccountConnection.sync(@tim, other)
    assert_enqueued(worker: Job, args: %{connected_account_id: other, kind: "mail"})
    table = Crm.Accounts.ConnectedAccountsTable.table()
    stale = Crm.ReadModels.get(table, id)
    disconnect(id)
    Crm.ReadModels.put(table, stale)
    assert {:error, :not_connected} = replace(id)
    assert {:error, :not_connected} = Job.enqueue(id, :scheduled)
    assert_closed(id)
  end

  test "a block and a changed calendar preference take effect before recording" do
    brian = person("brian@airbnb.com")

    for action <- [:block, :exclude] do
      id = account(:google)

      Req.Test.stub(Crm.Accounts.Providers, fn conn ->
        event =
          case action do
            :block ->
              {:ok, _} =
                ContractCall.command(@tim, "crm.block_handle", %{handle: "host@example.test"})

              google_event(%{"organizer" => %{"email" => "host@example.test"}})

            :exclude ->
              {:ok, _} =
                ContractCall.command(@tim, "crm.configure_calendar", %{
                  connected_account_id: id,
                  visibility: :metadata,
                  contact_policy: :none,
                  exclude_private_events: true
                })

              google_event(%{"visibility" => "private"})
          end

        Req.Test.json(conn, %{"items" => [event], "nextSyncToken" => "next"})
      end)

      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
      assert meetings(brian) == []
      assert Crm.Import.Sync.cursor(id, :calendar) == "next"
    end
  end

  test "a later sent message still creates the person matched by earlier batches" do
    id = account(:google)
    ids = Enum.map(1..11, &Integer.to_string/1)

    messages =
      Map.new(ids, fn key ->
        if key == "11" do
          {key, gmail_message(key, "tim@apple.dev", "future@airbnb.com")}
        else
          {key, gmail_message(key, "future@airbnb.com", "tim@apple.dev")}
        end
      end)

    gmail(ids, messages)
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    [%{person_id: person}] = ContractCall.rows(@tim, "crm.list_people")
    assert length(emails(person)) == 11
  end

  test "a competing attempt fences the old writer even with an unchanged cursor" do
    id = account(:google)
    {:ok, first} = Run.begin_attempt(id, :mail)
    {:ok, second} = Run.begin_attempt(id, :mail)
    assert {:error, :not_connected} = Sync.finish(first, nil)
    assert {:ok, :saved} = Sync.finish(second, nil)
    assert {:error, :not_connected} = Sync.finish(second, nil)
  end

  test "a completed cursor and its evidence roll back together" do
    id = account(:google)
    {:ok, run} = Run.begin_attempt(id, :calendar)
    stream = EhosContract.Key.stream(:calendar_import_attempt, [run.attempt])

    assert {:error, :interrupted} =
             Repo.transact(fn ->
               assert {:ok, :saved} = Sync.finish(run, "next")
               assert [_] = EhosContract.Store.read_stream(Repo, stream)
               assert "next" == Sync.cursor(id, :calendar)
               {:error, :interrupted}
             end)

    assert [] == EhosContract.Store.read_stream(Repo, stream)
    assert nil == Sync.cursor(id, :calendar)
    assert {:ok, :saved} = Sync.finish(run, "next")
    assert [_] = EhosContract.Store.read_stream(Repo, stream)
  end

  @key "crm.import_evidence:read_model:import_eligibility"

  defp drain_evidence do
    assert %{failing: []} = EhosContract.Testing.drain(only: [@key])
    Repo.all(from r in "import_eligibility", order_by: r.observation_position, select: r.data)
  end

  defp remember_failure(id, kind) do
    {:ok, run} = Run.start(id, kind)

    {:ok, _} =
      Run.write(run, fn account ->
        :ok = Crm.Import.Retry.remember(run, account, [%{"key" => "unavailable"}])
        {:ok, :saved}
      end)
  end

  defp mail_pass(id, keys, status, sender \\ fn _ -> "brian@airbnb.com" end) do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/gmail/v1/users/me/profile" ->
          Req.Test.json(conn, %{"historyId" => "1"})

        "/gmail/v1/users/me/messages" ->
          Req.Test.json(conn, %{"messages" => Enum.map(keys, &%{"id" => &1})})

        "/gmail/v1/users/me/history" ->
          Req.Test.json(conn, %{
            "historyId" => "2",
            "history" => [%{"messagesAdded" => Enum.map(keys, &%{"message" => %{"id" => &1}})}]
          })

        "/gmail/v1/users/me/messages/unavailable" when status != 200 ->
          Plug.Conn.send_resp(conn, status, "")

        "/gmail/v1/users/me/messages/" <> key ->
          Req.Test.json(conn, gmail_message(key, sender.(key), "tim@apple.dev"))
      end
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
  end

  test "partial mail, empty retry and fresh redelivery survive two rebuilds and a tail" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    remember_failure(id, :mail)
    mail_pass(id, ["m1"], 503)
    assert Sync.cursor(id, :mail) == nil
    assert [%{"revision_position" => pos} = partial] = drain_evidence()
    refute partial["completion_position"]
    assert [] == Eligibility.dates(:person, brian, @tim)
    mail_pass(id, [], 404)
    assert Sync.cursor(id, :mail) == "1"
    assert [^partial] = drain_evidence()
    assert [] == Eligibility.dates(:person, brian, @tim)
    mail_pass(id, ["m1", "m1"], 404)

    assert [^partial, %{"revision_position" => ^pos, "completion_position" => done} = fresh] =
             rows = drain_evidence()

    [observation, completion] =
      Repo.all(
        from e in EhosContract.Event,
          where: e.position in ^[fresh["observation_position"], done],
          order_by: e.position
      )
      |> Enum.map(&EhosContract.Consumer.decode!/1)

    assert :ok = Crm.Import.EligibilityTable.mail_import_completed(completion)
    assert :ok = Crm.Import.EligibilityTable.mail_revision_observed(observation)
    assert rows == drain_evidence()
    assert done > fresh["observation_position"]
    assert fresh["attempt_id"] != partial["attempt_id"]
    assert [_] = Eligibility.dates(:person, brian, @tim)

    for _ <- 1..2 do
      assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
      assert [] == Eligibility.dates(:person, brian, @tim)
      assert rows == drain_evidence()
      assert [_] = Eligibility.dates(:person, brian, @tim)
    end

    mail_pass(id, ["m1", "m2"], 404)
    assert [^partial, ^fresh, _] = tail = drain_evidence()
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert tail == drain_evidence()
    assert [_, _] = Eligibility.dates(:person, brian, @tim)
    disconnect(id)
    assert [_, _] = Eligibility.dates(:person, brian, @tim)

    for denied <- [["crm.find_person"], ["crm.emails_of_record"]] do
      assert [] == Eligibility.dates(:person, brian, Actor.credential("member-tim", denied))
    end

    assert [_, _] = Eligibility.dates(:person, brian, @tim)

    EhosContract.erase(:correspondent, Crm.Import.Ids.correspondent("brian@airbnb.com"),
      actor: Actor.system(:mail_sync)
    )

    assert [] == Eligibility.dates(:person, brian, @tim)
    after_erasure = drain_evidence()
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert after_erasure == drain_evidence()
    assert [] == Eligibility.dates(:person, brian, @tim)
    EhosContract.erase(:workspace_member, "member-tim", actor: Actor.system(:mail_sync))
    assert [] == drain_evidence()
    assert :ok = EhosContract.Subscription.rebuild(Repo, @key)
    assert [] == drain_evidence()
  end

  defp calendar_pass(id, patch, status) do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/calendar/v3/calendars/primary/events" ->
          Req.Test.json(conn, %{"items" => [google_event(patch)], "nextSyncToken" => "next"})

        "/calendar/v3/calendars/primary/events/unavailable" ->
          Plug.Conn.send_resp(conn, status, "")
      end
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    drain_evidence()
  end

  test "a failed change preserves the completed end until an unchanged retry, cancellation suppresses immediately" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    assert [original] = calendar_pass(id, %{}, 404)
    assert [~U[2026-11-05 15:30:00Z]] = Eligibility.dates(:person, brian, @tim)
    patch = %{"end" => %{"dateTime" => "2026-11-05T16:00:00Z"}}
    remember_failure(id, :calendar)
    assert [^original, pending] = calendar_pass(id, patch, 503)
    refute pending["completion_position"]
    assert [~U[2026-11-05 15:30:00Z]] = Eligibility.dates(:person, brian, @tim)
    assert [^original, ^pending, confirmed] = calendar_pass(id, patch, 404)
    assert confirmed["revision_position"] == pending["revision_position"]
    assert [~U[2026-11-05 16:00:00Z]] = Eligibility.dates(:person, brian, @tim)
    remember_failure(id, :calendar)
    assert [_, _, _, cancel] = calendar_pass(id, %{"status" => "cancelled"}, 503)
    refute cancel["completion_position"]
    assert [] == Eligibility.dates(:person, brian, @tim)
  end

  test "a completed ineligible replacement supersedes an earlier date" do
    brian = person("brian@airbnb.com")
    id = account(:google)

    for patch <- [
          %{"end" => %{"dateTime" => "2026-11-05T13:00:00Z"}},
          %{"start" => %{"date" => "2026-11-05"}, "end" => %{"date" => "2026-11-06"}},
          %{"end" => %{"dateTime" => "2099-12-01T10:00:00Z"}}
        ] do
      calendar_pass(id, %{}, 404)
      assert [_] = Eligibility.dates(:person, brian, @tim)
      calendar_pass(id, patch, 404)
      assert [] == Eligibility.dates(:person, brian, @tim)
    end
  end

  test "a thread-only association requires both current grants and disappears on unlink" do
    target = person("other@example.test")
    id = account(:google)
    mail_pass(id, ["m1"], 404)
    drain_evidence()
    params = %{message_thread_id: Crm.Import.Ids.of("thread", id, "thread-m1"), person_id: target}
    assert [] == Eligibility.dates(:person, target, @tim)
    assert {:ok, _} = ContractCall.command(@tim, "crm.link_thread", params)
    assert [_] = Eligibility.dates(:person, target, @tim)
    denied = Actor.credential("other", ~w(crm.find_person crm.emails_of_record))
    assert [] == Eligibility.dates(:person, target, denied)
    assert {:ok, _} = ContractCall.command(@tim, "crm.unlink_thread", params)
    assert [] == Eligibility.dates(:person, target, @tim)
  end

  test "a legacy source without observations is never certified by seeing it again" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    {:ok, account} = Crm.Accounts.Active.fetch(id)
    item = Crm.Import.Gmail.normalize(gmail_message("m1", "brian@airbnb.com", "tim@apple.dev"))
    assert {:ok, 1} = Crm.Import.Recorder.emails(account, [item], [])
    mail_pass(id, ["m1"], 404)
    assert [_] = emails(brian)
    assert [] == drain_evidence()
    assert [] == Eligibility.dates(:person, brian, @tim)
  end

  test "a batch rollback leaves neither a source nor an observation" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    {:ok, run} = Run.begin_attempt(id, :mail)
    item = Crm.Import.Gmail.normalize(gmail_message("m1", "brian@airbnb.com", "tim@apple.dev"))

    assert {:error, :interrupted} =
             Run.write(run, fn account ->
               assert {:ok, 1} =
                        Crm.Import.Recorder.emails(Map.put(account, :import_run, run), [item], [])

               assert 1 ==
                        Repo.aggregate(
                          from(e in EhosContract.Event,
                            where: e.type == "crm.import_evidence.mail_revision_observed"
                          ),
                          :count
                        )

               {:error, :interrupted}
             end)

    assert [] == emails(brian)
    assert [] == drain_evidence()
  end

  for defect <- [:wrong_count, :wrong_digest, :wrong_source] do
    @defect defect
    test "a first completion with #{defect} cannot be repaired by a later one or late observations" do
      id = account(:google)
      remember_failure(id, :mail)
      mail_pass(id, ["m1"], 503)
      [partial] = drain_evidence()
      {:ok, run} = Run.start(id, :mail)
      attempt = partial["attempt_id"]
      stream = EhosContract.Key.stream(:mail_import_attempt, [attempt])

      [obs] =
        EhosContract.Store.read_stream(Repo, stream) |> Enum.map(&EhosContract.Consumer.decode!/1)

      {1, digest} = Crm.Import.Evidence.manifest([obs])

      completion = %Crm.Contracts.ImportEvidence.Events.MailImportCompleted{
        attempt_id: attempt,
        connected_account_id: id,
        owner_id: run.owner,
        verified_source_position: run.source,
        observation_count: 1,
        manifest_digest: digest
      }

      invalid =
        case @defect do
          :wrong_count -> %{completion | observation_count: 0}
          :wrong_digest -> %{completion | manifest_digest: String.duplicate("0", 64)}
          :wrong_source -> %{completion | verified_source_position: run.source + 1}
        end

      for event <- [
            invalid,
            completion,
            %{obs | __meta__: nil}
          ] do
        assert {:ok, _} =
                 EhosContract.record(Crm.Contracts.ImportEvidence, event,
                   actor: Actor.system(:mail_sync)
                 )
      end

      assert [^partial] = drain_evidence()
      assert [] == Crm.Import.Evidence.confirmed(:mail, attempt)
    end
  end

  test "Graph sent items use send time after a failed pass and a fresh item lookup" do
    brian = person("brian@airbnb.com")
    id = account(:microsoft)

    raw = %{
      "id" => "out",
      "from" => %{"emailAddress" => %{"address" => "tim@apple.dev"}},
      "toRecipients" => [%{"emailAddress" => %{"address" => "brian@airbnb.com"}}],
      "receivedDateTime" => "2026-10-01T10:00:00Z",
      "sentDateTime" => "2026-10-01T09:00:00Z"
    }

    remember_failure(id, :mail)

    for pass <- [:partial, :retry] do
      if pass == :retry do
        {:ok, run} = Run.start(id, :mail)

        {:ok, _} =
          Run.write(run, fn account ->
            :ok = Crm.Import.Retry.remember(run, account, [%{"key" => "out"}])
            {:ok, :saved}
          end)
      end

      Req.Test.stub(Crm.Accounts.Providers, fn conn ->
        ["v1.0", "me", "mailFolders", folder, "messages", key] = conn.path_info
        assert Plug.Conn.fetch_query_params(conn).query_params["$select"] =~ "sentDateTime"

        cond do
          key == "delta" ->
            items = if pass == :partial and folder == "sentitems", do: [raw], else: []

            Req.Test.json(conn, %{
              "value" => items,
              "@odata.deltaLink" => "https://graph.microsoft.com/#{folder}"
            })

          key == "unavailable" and pass == :partial ->
            Plug.Conn.send_resp(conn, 503, "")

          key == "out" and folder == "sentitems" ->
            Req.Test.json(conn, raw)

          true ->
            Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
      drain_evidence()
      if pass == :partial, do: assert([] == Eligibility.dates(:person, brian, @tim))
    end

    assert [~U[2026-10-01 09:00:00Z]] = Eligibility.dates(:person, brian, @tim)
    assert [%{received_at: ~U[2026-10-01 10:00:00Z]}] = emails(brian)
    assert contacts([brian]) == [contact(brian, "2026-10-01T09:00:00Z", "stale")]
  end

  test "a parked lookup cannot certify partial mail until the provider redelivers it" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    remember_failure(id, :mail)

    for strike <- 1..3 do
      mail_pass(id, ["m1"], 503)
      assert Sync.cursor(id, :mail) == nil
      assert length(drain_evidence()) == strike
      assert [] == Eligibility.dates(:person, brian, @tim)
    end

    mail_pass(id, [], 503)
    assert Sync.cursor(id, :mail) == "1"
    assert Enum.all?(drain_evidence(), &is_nil(&1["completion_position"]))
    assert [] == Eligibility.dates(:person, brian, @tim)
    mail_pass(id, ["m1"], 503)
    assert [first, _, _, fresh] = drain_evidence()
    assert fresh["revision_position"] == first["revision_position"]
    assert is_integer(fresh["completion_position"])
    assert [_] = Eligibility.dates(:person, brian, @tim)

    {:ok, run} = Run.start(id, :mail)
    assert {:ok, []} = Crm.Import.Retry.pending(run)
    assert MapSet.new(["unavailable"]) == Crm.Import.Retry.unresolved(run, ["unavailable"])
    mail_pass(id, ["unavailable"], 200)
    assert MapSet.new() == Crm.Import.Retry.unresolved(run, ["unavailable"])
    drain_evidence()
    assert [_, _] = Eligibility.dates(:person, brian, @tim)
  end

  test "sender erasure before completion preserves the other sender in the same manifest" do
    brian = person("brian@airbnb.com")
    alice = person("alice@example.test")
    id = account(:google)
    {:ok, run} = Run.begin_attempt(id, :mail)

    items =
      for {key, sender} <- [{"a", "alice@example.test"}, {"b", "brian@airbnb.com"}] do
        Crm.Import.Gmail.normalize(gmail_message(key, sender, "tim@apple.dev"))
      end

    assert {:ok, 2} =
             Run.write(run, fn account ->
               Crm.Import.Recorder.emails(Map.put(account, :import_run, run), items, [])
             end)

    assert [_, _] = drain_evidence()

    EhosContract.erase(:correspondent, Crm.Import.Ids.correspondent("brian@airbnb.com"),
      actor: Actor.system(:mail_sync)
    )

    assert {:ok, :saved} = Sync.finish(run, "next")
    assert [%{"completion_position" => pos}, %{"completion_position" => pos}] = drain_evidence()
    assert is_integer(pos)
    assert [] == Eligibility.dates(:person, brian, @tim)
    assert [_] = Eligibility.dates(:person, alice, @tim)
  end

  test "Graph calendar confirms the exact partial revision on retry and suppresses a pending removal" do
    brian = person("brian@airbnb.com")
    id = account(:microsoft)

    event = %{
      "id" => "ev1",
      "iCalUId" => "meeting@example.test",
      "start" => %{"dateTime" => "2026-11-05T15:00:00", "timeZone" => "UTC"},
      "end" => %{"dateTime" => "2026-11-05T15:30:00", "timeZone" => "UTC"},
      "organizer" => %{"emailAddress" => %{"address" => "tim@apple.dev"}},
      "attendees" => [%{"emailAddress" => %{"address" => "brian@airbnb.com"}}]
    }

    remember_failure(id, :calendar)
    assert [partial] = graph_calendar_pass(id, event, 503)
    refute partial["completion_position"]
    assert nil == Sync.cursor(id, :calendar)
    assert [] == Eligibility.dates(:person, brian, @tim)
    assert [^partial, fresh] = graph_calendar_pass(id, event, 404)
    assert fresh["revision_position"] == partial["revision_position"]
    assert is_integer(fresh["completion_position"])
    assert [~U[2026-11-05 15:30:00Z]] = Eligibility.dates(:person, brian, @tim)
    removed = %{"id" => "ev1", "@removed" => %{"reason" => "deleted"}}
    assert [^partial, ^fresh, cancel] = graph_calendar_pass(id, removed, 503)
    refute cancel["completion_position"]
    assert [] == Eligibility.dates(:person, brian, @tim)
  end

  defp graph_calendar_pass(id, event, status) do
    Req.Test.stub(Crm.Accounts.Providers, fn conn ->
      case conn.request_path do
        "/v1.0/me/calendarView/delta" ->
          Req.Test.json(conn, %{
            "value" => [event],
            "@odata.deltaLink" => "https://graph.microsoft.com/v1.0/me/calendarView/delta?token=1"
          })

        "/v1.0/me/calendar/events/unavailable" ->
          Plug.Conn.send_resp(conn, status, "")
      end
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    drain_evidence()
  end

  test "one visible date costs the same with five or 120 unrelated observations in its attempt" do
    id = account(:google)

    counts =
      for size <- [5, 120] do
        sender = "target#{size}@example.test"
        target = person(sender)
        keys = for n <- 0..size, do: "#{size}-#{n}"

        mail_pass(id, keys, 404, fn key ->
          if key == hd(keys), do: sender, else: "other@example.test"
        end)

        rows = drain_evidence()
        attempt = List.last(rows)["attempt_id"]

        assert Enum.count(
                 rows,
                 &(&1["attempt_id"] == attempt and is_integer(&1["completion_position"]))
               ) == size + 1

        count_date_queries(target)
      end

    assert [small, large] = counts
    assert small > 0
    assert large == small
  end

  @contact_grants ~w(crm.last_contacts crm.find_person crm.list_people crm.list_companies crm.find_company crm.emails_of_record crm.meetings_of_record crm.connected_accounts_of_member)
  @mail_time "2026-09-21T14:13:20.000Z"
  @meeting_time "2026-11-05T15:30:00Z"

  defp contacts(ids, opts \\ []) do
    token =
      EhosContract.Auth.Testing.credential(
        opts[:viewer] || "member-tim",
        @contact_grants -- (opts[:without] || []),
        opts[:scopes] || %{}
      )

    url =
      "/api/queries/crm.last_contacts?kind=#{opts[:kind] || "person"}&" <>
        URI.encode_query(Enum.map(ids, &{"record_ids", &1}))

    Phoenix.ConnTest.build_conn()
    |> Plug.Conn.put_req_header("authorization", "Bearer " <> token)
    |> Phoenix.ConnTest.dispatch(CrmWeb.Endpoint, :get, url, nil)
    |> CrmWeb.ApiCase.rows()
  end

  defp contact(id, at, freshness),
    do: %{"record_id" => id, "last_contact_at" => at, "freshness" => freshness}

  test "Anna and Ben see only their channels and never another owner's import health" do
    brian = person("brian@airbnb.com")
    other = person("other@example.test")
    id = account(:google)
    mail_pass(id, ["m1"], 404)
    calendar_pass(id, %{}, 404)

    assert contacts([brian, other]) == [
             contact(brian, @meeting_time, "current"),
             contact(other, nil, "current")
           ]

    assert contacts([brian], viewer: "anna") == [contact(brian, @meeting_time, "unavailable")]

    assert contacts([brian], viewer: "ben", without: ["crm.meetings_of_record"]) == [
             contact(brian, @mail_time, "unavailable")
           ]

    assert contacts([brian], scopes: %{"crm.meetings_of_record" => %{"record_id" => [brian]}}) ==
             [contact(brian, @mail_time, "current")]

    assert contacts([brian], without: ["crm.connected_accounts_of_member"]) == [
             contact(brian, @meeting_time, "unavailable")
           ]

    assert contacts([brian], without: ["crm.find_person"]) == []
    assert contacts([brian], without: ["crm.list_people"]) == []

    assert contacts([brian], without: ["crm.emails_of_record", "crm.meetings_of_record"]) == [
             contact(brian, nil, "unavailable")
           ]

    assert contacts([brian]) == [contact(brian, @meeting_time, "current")]
    disconnect(id)
    assert contacts([brian]) == [contact(brian, @meeting_time, "unavailable")]
    EhosContract.erase(:workspace_member, "member-tim", actor: Actor.system(:mail_sync))
    assert contacts([brian], viewer: "anna") == [contact(brian, nil, "unavailable")]
  end

  test "a company needs a current visible participant, never a link alone" do
    brian = person("brian@airbnb.com")
    other = person("other@example.test")
    id = account(:google)
    mail_pass(id, ["m1"], 404)
    drain_evidence()
    company = CrmWeb.LiveCase.given("crm.add_company", %{name: "Customer"}, :company_id)
    params = %{message_thread_id: Crm.Import.Ids.of("thread", id, "thread-m1")}

    for target <- [%{person_id: other}, %{company_id: company}] do
      assert {:ok, _} = ContractCall.command(@tim, "crm.link_thread", Map.merge(params, target))
    end

    assert contacts([other]) == [contact(other, nil, "stale")]
    assert contacts([company], kind: "company") == [contact(company, nil, "stale")]

    assert {:ok, _} =
             ContractCall.command(@tim, "crm.move_person_to_company", %{
               person_id: brian,
               company_id: company
             })

    assert contacts([company], kind: "company") == [contact(company, @mail_time, "stale")]

    assert contacts([company], kind: "company", without: ["crm.list_people"]) == [
             contact(company, nil, "stale")
           ]

    assert {:ok, _} = ContractCall.command(@tim, "crm.delete_person", %{person_id: brian})
    assert contacts([company], kind: "company") == [contact(company, nil, "stale")]
    assert contacts([brian]) == []
  end

  test "a lagging mailbox cannot hide another connection or lend it a date" do
    a = person("a@example.test")
    b = person("b@example.test")
    first = account(:google)
    second = account(:google)
    mail_pass(first, ["one"], 404, fn _ -> "a@example.test" end)
    drain_evidence()
    mail_pass(second, ["two"], 404, fn _ -> "b@example.test" end)
    mail = [without: ["crm.meetings_of_record"]]

    assert contacts([a, b], mail) == [
             contact(a, @mail_time, "unavailable"),
             contact(b, nil, "unavailable")
           ]

    drain_evidence()

    assert contacts([a, b], mail) == [
             contact(a, @mail_time, "current"),
             contact(b, @mail_time, "current")
           ]

    EhosContract.erase(:correspondent, Crm.Import.Ids.correspondent("b@example.test"),
      actor: Actor.system(:mail_sync)
    )

    assert contacts([a, b], mail) == [
             contact(a, @mail_time, "current"),
             contact(b, nil, "current")
           ]

    EhosContract.erase(:person, a, actor: Actor.system(:mail_sync))
    assert contacts([a, b], mail) == []
  end

  test "a failed replacement retains the previous end, a cancellation suppresses it immediately" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    mail_pass(id, ["m1"], 404)
    calendar_pass(id, %{}, 404)
    patch = %{"end" => %{"dateTime" => "2026-11-05T16:00:00Z"}}
    remember_failure(id, :calendar)
    calendar_pass(id, patch, 503)
    assert contacts([brian]) == [contact(brian, @meeting_time, "stale")]
    assert contacts([brian], viewer: "ben") == [contact(brian, @meeting_time, "unavailable")]
    # The replacement is complete, but a separate lookup is still outstanding.
    calendar_pass(id, patch, 404)
    assert contacts([brian]) == [contact(brian, "2026-11-05T16:00:00Z", "stale")]
    calendar_pass(id, %{"end" => %{"dateTime" => "2099-12-01T10:00:00Z"}}, 404)
    assert contacts([brian]) == [contact(brian, @mail_time, "stale")]
    calendar_pass(id, %{}, 404)
    remember_failure(id, :calendar)
    calendar_pass(id, %{"status" => "cancelled"}, 503)
    assert contacts([brian]) == [contact(brian, @mail_time, "stale")]
  end

  test "empty retries cannot certify failed mail, even after parking or duplicate delivery" do
    brian = person("brian@airbnb.com")
    id = account(:google)
    mail = [without: ["crm.meetings_of_record"]]
    remember_failure(id, :mail)

    for _ <- 1..3 do
      mail_pass(id, ["m1"], 503)
      drain_evidence()
      assert contacts([brian], mail) == [contact(brian, nil, "stale")]
    end

    mail_pass(id, [], 503)
    drain_evidence()
    assert contacts([brian], mail) == [contact(brian, nil, "stale")]
    mail_pass(id, ["m1", "m1"], 503)
    drain_evidence()
    assert contacts([brian], mail) == [contact(brian, @mail_time, "stale")]
    mail_pass(id, ["unavailable"], 200)
    drain_evidence()
    assert contacts([brian], mail) == [contact(brian, @mail_time, "current")]
    {:ok, _} = Run.begin_attempt(id, :mail)
    assert contacts([brian], mail) == [contact(brian, @mail_time, "stale")]
  end

  test "only the incoming sender counts, and outbound Gmail has no verified date" do
    sender = person("sender@example.test")
    other = person("other@example.test")
    id = account(:google)

    gmail(["incoming", "sent"], %{
      "incoming" =>
        gmail_message("incoming", "sender@example.test", "tim@apple.dev",
          headers: [%{"name" => "Cc", "value" => "other@example.test"}]
        ),
      "sent" => gmail_message("sent", "tim@apple.dev", "other@example.test", labels: ["SENT"])
    })

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    drain_evidence()

    assert contacts([sender, other]) == [
             contact(sender, @mail_time, "stale"),
             contact(other, nil, "stale")
           ]
  end

  test "forty meetings with several completed attempts use the same reads as one" do
    id = account(:google)
    brian = person("brian@airbnb.com")
    mail_pass(id, ["one"], 404)

    counts =
      for range <- [1..1, 2..12, 13..40] do
        google_calendar(for n <- range, do: google_event(%{"id" => "meeting-#{n}"}))
        assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
        drain_evidence()
        assert length(meetings(brian)) == range.last

        count_queries(fn ->
          assert contacts([brian]) == [contact(brian, @meeting_time, "current")]
        end)
      end

    assert [one, one, one] = counts
    assert one in 1..50
  end

  test "query count grows by chunks across visible participants, attempts and connections" do
    first = account(:google)
    second = account(:google)
    people = Map.new(1..100, fn n -> {n, person("p#{n}@example.test")} end)

    counts =
      for {id, range} <- [{first, 1..1}, {first, 2..20}, {second, 21..40}, {second, 41..101}] do
        keys = Enum.map(range, &to_string/1)
        mail_pass(id, keys, 404, fn n -> "p#{if n == "101", do: "100", else: n}@example.test" end)
        drain_evidence()
        ids = for i <- 1..min(range.last, 100), do: people[i]

        count_queries(fn ->
          assert contacts(ids) == Enum.map(ids, &contact(&1, @mail_time, "stale"))
        end)
      end

    assert contacts([person("extra@example.test") | Map.values(people)]) == []
    assert [one, twenty, forty, boundary] = counts
    assert one <= 40
    assert one > 0
    assert {one, one, one + 3} == {twenty, forty, boundary}
  end

  defp count_date_queries(target),
    do: count_queries(fn -> assert [_] = Eligibility.dates(:person, target, @tim) end)

  defp count_queries(run) do
    ref = make_ref()
    counter = :counters.new(1, [])

    :ok =
      :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.count_query/4, {self(), counter})

    try do
      run.()
      :counters.get(counter, 1)
    after
      :telemetry.detach(ref)
    end
  end

  def count_query(_, _, _, {pid, counter}) when pid == self(), do: :counters.add(counter, 1, 1)
  def count_query(_, _, _, _), do: :ok

  defp replace(id),
    do:
      Tokens.put(id, :google, %{
        access_token: "replacement",
        refresh_token: "fresh",
        expires_at: DateTime.add(DateTime.utc_now(), 3600)
      })

  defp disconnect(id) do
    assert {:ok, _} =
             ContractCall.command(@tim, "crm.disconnect_account", %{connected_account_id: id})
  end

  defp assert_closed(id) do
    refute Tokens.connected?(id)
    assert Crm.Import.Sync.status(id) == %{}
  end

  defp advance(id, kind, cursor) do
    {:ok, run} = Crm.Import.Run.start(id, kind)
    {:ok, :saved} = Crm.Import.Sync.done(run, cursor)
  end
end

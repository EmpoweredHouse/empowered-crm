defmodule Crm.Import.ImportTest do
  use Crm.DataCase, async: false
  use Oban.Testing, repo: Crm.Repo

  import Ecto.Query

  alias Crm.Accounts.Tokens
  alias Crm.Import.Job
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
                "start" => %{"dateTime" => "2026-11-05T15:00:00.0000000"},
                "end" => %{"dateTime" => "2026-11-05T15:30:00.0000000"},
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

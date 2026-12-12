defmodule Crm.Import.ReconnectTest do
  use CrmWeb.LiveCase
  import Ecto.Query
  use Oban.Testing, repo: Crm.Repo

  alias Crm.Accounts.{Providers, RetainedHistory, Tokens}
  alias Crm.Import.{Ids, Job, Retry, Run, Sync}
  alias CrmWeb.{AccountConnection, ContractCall}
  alias EhosContract.{Actor, Key, Store}

  @owner Actor.credential("member-tim", member_capabilities())
  @peer Actor.credential("member-peer", member_capabilities())
  @address "owner@example.test"

  setup do
    assert Application.fetch_env!(:crm, Providers)[:req_options][:plug] == {Req.Test, Providers}
    :ok
  end

  for provider <- [:google, :microsoft] do
    @provider provider
    for channel <- [:mail, :calendar],
        {last, selection} <- [{:metadata, :share_everything}, {:share_everything, :metadata}] do
      @channel channel
      @last last
      @selection selection

      @tag :control
      test "#{provider} #{channel} #{last} → #{selection} keeps last policy and imports a new item once" do
        {a, b} = reconnect(@provider, @channel, @last, @selection)
        sync(b, @channel, ["new"])
        sync(b, @channel, ["new"])
        assert bindings([a, b], @channel, "known") == [{a, level(@last)}]
        assert bindings([a, b], @channel, "new") == [{b, level(@selection)}]
      end

      @tag :repeat
      test "#{provider} #{channel} #{last} → #{selection} retains one original on mixed reconnect page" do
        {a, b} = reconnect(@provider, @channel, @last, @selection)
        sync(b, @channel, ["known", "new"])
        sync(b, @channel, ["known", "new"])
        assert bindings([a, b], @channel, "new") == [{b, level(@selection)}]
        assert bindings([a, b], @channel, "known") == [{a, level(@last)}]
      end
    end

    @tag :control
    test "#{provider} independent mailbox with a matching key continues after another disconnect" do
      a = authorized(@provider, @address, "source-a")
      configure(a, :metadata)
      sync(a, :mail, ["known"])
      b = authorized(@provider, "other@example.test", "source-b")
      configure(b, :share_everything)
      given("crm.disconnect_account", %{connected_account_id: a})
      sync(b, :mail, ["known", "new"])
      assert bindings([a, b], :mail, "known") == [{a, :metadata}, {b, :everything}]
      assert bindings([a, b], :mail, "new") == [{b, :everything}]
    end

    test "#{provider} a different address for the same synthetic source opens a second connection" do
      a = authorized(@provider, @address, "source-a")
      configure(a, :metadata)
      sync(a, :mail, ["known"])
      b = authorized(@provider, "alias@example.test", "source-a")
      assert b != a
      sync(b, :mail, ["known"])
      assert bindings([a, b], :mail, "known") == [{a, :metadata}]
    end

    for kind <- [:mail, :calendar] do
      @kind kind
      test "#{provider} #{kind} defers changed keys and imports unseen backfill" do
        {a, b} = reconnect(@provider, @kind, :metadata, :share_everything)
        sync(b, @kind, ["moved", "unseen"])
        assert bindings([a, b], @kind, "known") == [{a, :metadata}]

        assert bindings([a, b], @kind, "unseen") == [{b, :everything}]
        assert bindings([a, b], @kind, "moved") == []
        sync(b, @kind, ["moved", "known"])
        assert [%{"$eh" => "enc1"}] = pending_refs(b)
        sync(b, @kind, ["new"])
        assert bindings([a, b], @kind, "moved") == [{b, :everything}]
        assert pending_refs(b) == []
      end
    end

    test "#{provider} retains a revision and ignores later changes and cancellations across three periods" do
      a = authorized(@provider, @address, "source-a")
      configure(a, :metadata)
      sync(a, :calendar, ["known"])
      sync(a, :calendar, ["revision"])
      id = Ids.of("meeting", a, "known")
      stream = Key.stream(:calendar_event, [id])

      assert [_, %{type: "crm.calendar.meeting_changed"}] =
               before = Store.read_stream(Crm.Repo, stream, 0)

      given("crm.disconnect_account", %{connected_account_id: a})
      b = authorized(@provider, @address, "source-a")
      sync(b, :calendar, ["unseen"])
      given("crm.disconnect_account", %{connected_account_id: b})
      c = authorized(@provider, @address, "source-a")
      sync(c, :calendar, ["later", "new"])
      sync(c, :calendar, ["cancel"])
      assert bindings([a, b, c], :calendar, "known") == [{a, :metadata}]
      assert bindings([a, b, c], :calendar, "new") == [{c, :metadata}]
      assert Store.read_stream(Crm.Repo, stream, 0) == before
      assert ContractCall.rows(@owner, "crm.list_people") == []
    end

    test "#{provider} a missing key leaves a sealed page reference without blocking other meetings" do
      id = authorized(@provider, @address, "source-a")
      sync(id, :calendar, ["missing", "new"])
      assert bindings([id], :calendar, "new") == [{id, :metadata}]
      assert [%{"$eh" => "enc1"}] = pending_refs(id)
      given("crm.disconnect_account", %{connected_account_id: id})
      assert pending_refs(id) == []
    end

    test "#{provider} refuses reauthorization after the default calendar changes behind the same profile" do
      id = authorized(@provider, @address, "source-a")
      generation = Tokens.generation(id, @provider)
      {:ok, pending} = AccountConnection.begin_oauth(@owner, @provider, %{"reauthorize" => id})

      Crm.ProviderFixture.stub(@address, "source-a", %{
        "/v1.0/me/calendar" => %{"id" => "replacement", "isDefaultCalendar" => true},
        "/calendar/v3/users/me/calendarList/primary" => %{
          "id" => "replacement",
          "accessRole" => "owner",
          "primary" => true
        }
      })

      assert {:error, :source_mismatch} =
               AccountConnection.complete(
                 @owner,
                 @provider,
                 "code",
                 pending,
                 "https://crm.example.test/callback"
               )

      assert Tokens.generation(id, @provider) == generation
    end

    test "#{provider} no mailbox proof means no opening, credentials or job" do
      Crm.ProviderFixture.stub(@address, "source-a", %{
        "/v1.0/me/mailFolders/inbox" => %{},
        "/gmail/v1/users/me/profile" => %{"emailAddress" => "other@example.test"}
      })

      assert {:error, _} =
               AccountConnection.complete(
                 @owner,
                 @provider,
                 "code",
                 begin_flow(@provider),
                 "https://crm.example.test/callback"
               )

      assert accounts() == []
      refute_enqueued(worker: Job)
    end

    @tag :reassignment
    test "#{provider} reassignment of the same handle cannot rotate the old source's token" do
      id = authorized(@provider, @address, "source-a")
      generation = Tokens.generation(id, @provider)
      {:ok, pending} = AccountConnection.begin_oauth(@owner, @provider, %{"reauthorize" => id})
      result = complete(@owner, @provider, pending, @address, "source-b")

      assert {match?({:error, _}, result), Tokens.generation(id, @provider) == generation} ==
               {true, true}
    end
  end

  test "binding rejects a different provider, owner, missing evidence and a second recording" do
    id =
      given("crm.connect_account", %{provider: :google, handle: @address}, :connected_account_id)

    sources = %{
      issuer: "https://accounts.google.com",
      mail: Jason.encode!(["subject"]),
      calendar: Jason.encode!(["subject", "primary-calendar"])
    }

    for {owner, provider, proof} <- [
          {@peer.subject, :google, sources},
          {@owner.subject, :microsoft, sources},
          {@owner.subject, :google, Map.delete(sources, :calendar)}
        ] do
      assert {:error, :source_mismatch} =
               Crm.Accounts.Sources.install(id, owner, provider, proof, false)
    end

    assert :ok = Crm.Accounts.Sources.install(id, @owner.subject, :google, sources, false)

    assert {:error, :source_mismatch} =
             Crm.Accounts.Sources.install(id, @owner.subject, :google, sources, false)

    for unit <- [:verified_mailbox, :verified_calendar] do
      assert [%{stream_version: 1}] = Store.read_stream(Crm.Repo, Key.stream(unit, [id]), 0)
    end
  end

  test "an unverified legacy original holds back only possible copies" do
    id =
      given("crm.connect_account", %{provider: :google, handle: @address}, :connected_account_id)

    {:ok, account} = Crm.Accounts.Active.fetch(id)

    assert {:ok, 1} =
             Crm.Import.Recorder.emails(account, [Crm.Import.Gmail.normalize(gmail("known"))], [])

    given("crm.disconnect_account", %{connected_account_id: id})

    live = authorized(:google, @address, "source-a")
    sync(live, :mail, ["known", "moved", "new"])
    assert bindings([id, live], :mail, "known") == [{id, :everything}]
    assert bindings([id, live], :mail, "moved") == []
    assert bindings([id, live], :mail, "new") == [{live, :subject}]
    assert length(pending_refs(live)) == 2
  end

  test "legacy credentials cannot be rebound to a profile at the old address" do
    id =
      given("crm.connect_account", %{provider: :google, handle: @address}, :connected_account_id)

    :ok = Tokens.put(id, :google, %{access_token: "fixture"})
    generation = Tokens.generation(id, :google)
    {:ok, pending} = AccountConnection.begin_oauth(@owner, :google, %{"reauthorize" => id})
    assert {:error, :source_mismatch} = complete(@owner, :google, pending, @address, "source-a")
    assert generation == Tokens.generation(id, :google)
    refute_enqueued(worker: Job)
    assert {:error, :not_connected} = Run.start(id, :mail)
  end

  test "conflicting proof prevents rotation and leaves only the affected channel unresolved" do
    id = authorized(:google, @address, "source-a")
    generation = Tokens.generation(id, :google)

    event = %Crm.Contracts.Accounts.Events.MailSourceVerified{
      connected_account_id: id,
      owner_id: @owner.subject,
      provider: :google,
      issuer: "https://accounts.google.com",
      resource_id: "conflicting"
    }

    assert {:ok, _} =
             EhosContract.record(Crm.Contracts.Accounts, event,
               actor: Actor.system(:mail_sync),
               idempotency_key: Ecto.UUID.generate()
             )

    {:ok, pending} = AccountConnection.begin_oauth(@owner, :google, %{"reauthorize" => id})
    assert {:error, :source_mismatch} = complete(@owner, :google, pending, @address, "source-a")
    assert generation == Tokens.generation(id, :google)
    Req.Test.stub(Providers, fn _ -> flunk("invalid binding reached provider") end)
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
    sync(id, :calendar, ["known"])
    assert bindings([id], :mail, "known") == []
    assert bindings([id], :calendar, "known") == [{id, :metadata}]
    assert pending_refs(id) == []
  end

  @consumer "9188040d-6c67-4c5b-b112-36a304b66dad"
  @object "00000000-0000-0000-1234-56789abcdef0"

  test "Microsoft personal tenant accepts identical opaque object IDs" do
    Crm.ProviderFixture.stub(@address, @object, %{}, @consumer)
    assert {:ok, :queued} = microsoft_sign_in()
    [account] = accounts()
    assert {:ok, _} = Run.start(account.connected_account_id, :mail)
  end

  test "Microsoft personal tenant refuses a Graph ID matching only the object suffix" do
    profile = %{"id" => "123456789abcdef0", "mail" => @address}
    Crm.ProviderFixture.stub(@address, @object, %{"/v1.0/me" => profile}, @consumer)
    assert {:error, :invalid_issuer} = microsoft_sign_in()
    assert accounts() == []
    refute_enqueued(worker: Job)
  end

  for status <- [404, 410] do
    @status status
    test "Graph retry checks sent items after inbox #{status} and records the clarified copy once" do
      {a, b} = reconnect(:microsoft, :mail, :metadata, :share_everything)
      sync(b, :mail, ["moved"])
      assert [_] = pending_refs(b)

      graph_retry(b, fn
        "inbox", "moved" -> @status
        "sentitems", "moved" -> Map.put(outlook("resolved"), "id", "moved")
      end)

      assert bindings([a, b], :mail, "moved") == [{b, :everything}]
      assert pending_refs(b) == []
    end
  end

  for status <- [401, 403, 429] do
    @status status
    test "Graph #{status} stops the entire retry pass without losing untried work" do
      {_, b} = reconnect(:microsoft, :mail, :metadata, :share_everything)
      sync(b, :mail, ["moved", "other-copy"])

      graph_retry(b, fn "inbox", key ->
        send(self(), {:attempt, key})
        @status
      end)

      assert_received {:attempt, first}
      refute_received {:attempt, _}

      graph_retry(b, fn "inbox", key ->
        send(self(), {:attempt, key})
        Map.put(outlook("resolved"), "id", key)
      end)

      assert_received {:attempt, second}
      assert first != second
      assert pending_refs(b) == []
    end
  end

  test "ambiguous and unavailable references park sealed, while another delta can clarify one" do
    {a, b} = reconnect(:microsoft, :mail, :metadata, :share_everything)
    sync(b, :mail, ["moved", "other-copy"])

    for _ <- 1..4 do
      graph_retry(b, fn
        "inbox", "moved" ->
          send(self(), :ambiguous)
          outlook("moved")

        "inbox", "other-copy" ->
          send(self(), :missing)
          404

        "sentitems", "other-copy" ->
          410
      end)
    end

    for _ <- 1..3 do
      assert_received :ambiguous
      assert_received :missing
    end

    refute_received :ambiguous
    refute_received :missing
    sync(b, :mail, ["moved", "new"])
    assert bindings([a, b], :mail, "new") == [{b, :everything}]
    assert bindings([a, b], :mail, "moved") == []
    assert [%{"$eh" => "enc1"}, %{"$eh" => "enc1"}] = pending_refs(b)
    sync(b, :mail, ["no-hint"])
    assert bindings([a, b], :mail, "moved") == []
    sync(b, :mail, ["clarified"])
    assert bindings([a, b], :mail, "moved") == [{b, :everything}]
    assert [_] = pending_refs(b)
    given("crm.disconnect_account", %{connected_account_id: b})
    assert pending_refs(b) == []
  end

  test "the eleventh reference gets a turn before a second pass over failed lookups" do
    {_, id} = reconnect(:microsoft, :mail, :metadata, :share_everything)
    keys = for n <- 1..11, do: "copy-#{n}"
    sync(id, :mail, keys)

    graph_retry(id, fn "inbox", key ->
      send(self(), {:failed, key})
      503
    end)

    tried =
      for _ <- 1..10 do
        assert_received {:failed, key}
        key
      end

    refute_received {:failed, _}
    [waiting] = keys -- tried

    recover = fn "inbox", key ->
      send(self(), {:recovered, key})
      Map.put(outlook("resolved-#{key}"), "id", key)
    end

    graph_retry(id, recover)
    assert_received {:recovered, first}
    assert first == waiting
    assert [_] = pending_refs(id)
    graph_retry(id, recover)
    assert pending_refs(id) == []
    for key <- keys, do: assert(bindings([id], :mail, key) == [{id, :everything}])
  end

  test "erasure during a keyless fetch leaves the last committed cursor intact" do
    id = authorized(:google, @address, "source-a")
    sync(id, :calendar, [])
    before = Sync.cursor(id, :calendar)

    Req.Test.stub(Providers, fn conn ->
      EhosContract.erase(:workspace_member, @owner.subject, actor: Actor.system(:mail_sync))
      Req.Test.json(conn, %{"items" => [meeting("missing")], "nextSyncToken" => "unsafe"})
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "calendar"})
    assert Sync.cursor(id, :calendar) == before
    assert pending_refs(id) == []
  end

  test "an empty replay cannot prove a keyless item resolved" do
    id = authorized(:google, @address, "source-a")
    sync(id, :calendar, ["missing"])
    for _ <- 1..4, do: sync(id, :calendar, [])

    assert [3] ==
             Crm.Repo.all(
               from r in "import_retries",
                 where: r.connected_account_id == ^id,
                 select: r.attempts
             )

    assert [%{"$eh" => "enc1"}] = pending_refs(id)
  end

  test "refusing to seal a reference after erasure returns an error" do
    id = authorized(:google, @address, "source-a")
    {:ok, run} = Run.start(id, :calendar)
    {:ok, account} = Crm.Accounts.Active.fetch(id)
    EhosContract.erase(:workspace_member, @owner.subject, actor: Actor.system(:mail_sync))
    assert {:error, :subject_erased} = Retry.remember(run, account, [%{"page" => nil}])
    assert pending_refs(id) == []
    assert Sync.cursor(id, :calendar) == nil
  end

  test "Microsoft requires a tenant and the same object at Graph and sign-in" do
    for overrides <- [
          %{"/token" => %{"access_token" => "fixture"}},
          %{"/v1.0/me" => %{"id" => "different", "mail" => @address}}
        ] do
      Crm.ProviderFixture.stub(@address, "source-a", overrides)

      assert {:error, :invalid_issuer} =
               AccountConnection.complete(
                 @owner,
                 :microsoft,
                 "code",
                 begin_flow(:microsoft),
                 "https://crm.example.test/callback"
               )

      assert accounts() == []
    end
  end

  test "erasure prevents pending work and destroys access to the owner's source and retry references" do
    {_, id} = reconnect(:google, :mail, :metadata, :share_everything)
    sync(id, :mail, ["moved"])
    assert [%{"$eh" => "enc1"}] = pending_refs(id)

    assert [%{payload: %{"issuer" => %{"$eh" => "enc1"}, "resource_id" => %{"$eh" => "enc1"}}}] =
             Store.read_stream(Crm.Repo, Key.stream(:verified_mailbox, [id]), 0)

    EhosContract.erase(:workspace_member, @owner.subject, actor: Actor.system(:mail_sync))
    assert {:error, :not_connected} = Run.start(id, :mail)

    assert EhosContract.Personal.for_reading(Crm.Repo, [{:workspace_member, @owner.subject}]) ==
             %{}

    Req.Test.stub(Providers, fn _ -> flunk("erased owner reached provider") end)
    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
  end

  defp microsoft_sign_in do
    AccountConnection.complete(
      @owner,
      :microsoft,
      "code",
      begin_flow(:microsoft),
      "https://crm.example.test/callback"
    )
  end

  defp graph_retry(id, response) do
    Req.Test.stub(Providers, fn conn ->
      ["v1.0", "me", "mailFolders", folder, "messages", key] = conn.path_info
      body = if key == "delta", do: %{"value" => []}, else: response.(folder, key)

      case body do
        status when is_integer(status) -> Plug.Conn.send_resp(conn, status, "")
        message -> Req.Test.json(conn, message)
      end
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: "mail"})
  end

  defp pending_refs(id) do
    Crm.Repo.all(
      from r in "import_retries", where: r.connected_account_id == ^id, select: r.reference
    )
  end

  defp reconnect(provider, channel, last, selection) do
    a = authorized(provider, @address, "source-a")
    configure(a, selection)
    sync(a, channel, ["known"])
    configure(a, last)
    given("crm.disconnect_account", %{connected_account_id: a})
    assert {:error, :not_connected} = Run.start(a, channel)
    assert bindings([a], channel, "known") == [{a, level(last)}]
    b = authorized(provider, @address, "source-a")
    assert a != b
    configure(b, selection)
    {a, b}
  end

  defp accounts do
    {:ok, rows} =
      ContractCall.query(@owner, "crm.connected_accounts_of_member", %{owner_id: @owner.subject})

    rows
  end

  defp begin_flow(provider) do
    {:ok, pending} =
      AccountConnection.begin_oauth(@owner, provider, %{
        "target" => "new",
        "mail" => "subject",
        "calendar" => "metadata"
      })

    pending
  end

  defp complete(actor, provider, pending, address, source) do
    Crm.ProviderFixture.stub(address, source)

    AccountConnection.complete(
      actor,
      provider,
      "fixture",
      pending,
      "https://crm.example.test/callback"
    )
  end

  defp authorized(provider, address, source) do
    assert {:ok, :queued} = complete(@owner, provider, begin_flow(provider), address, source)
    [id] = for row <- accounts(), row.handle == address, do: row.connected_account_id
    id
  end

  defp configure(id, visibility) do
    given("crm.configure_mail", %{
      connected_account_id: id,
      visibility: visibility,
      contact_policy: :none,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given("crm.configure_calendar", %{
      connected_account_id: id,
      visibility: visibility,
      contact_policy: :none,
      exclude_private_events: false
    })
  end

  defp level(:share_everything), do: :everything
  defp level(:metadata), do: :metadata

  defp bindings(ids, channel, key) do
    {type, kind, field} =
      case channel do
        :mail -> {"crm.messages.email_imported", "message", "message_id"}
        :calendar -> {"crm.calendar.meeting_imported", "meeting", "calendar_event_id"}
      end

    {events, _} = Store.read_query(Crm.Repo, [%{types: [type], tags: []}])
    field_atom = if channel == :mail, do: :message_id, else: :calendar_event_id
    candidates = Enum.map(ids, &Ids.of(kind, &1, key))

    query =
      for candidate <- candidates, do: %{types: [type], tags: [Key.tag(field_atom, candidate)]}

    {targeted, _} = Store.read_query(Crm.Repo, query)

    assert Enum.map(targeted, & &1.position) ==
             for(e <- events, e.payload[field] in candidates, do: e.position)

    policies = RetainedHistory.resolve(ids, channel, @peer)

    for event <- events,
        id = event.payload["connected_account_id"],
        id in ids,
        event.payload[field] == Ids.of(kind, id, key) do
      policy = Map.fetch!(policies, id)
      assert policy.opened_at < event.position
      assert is_nil(policy.closed_at) or event.position < policy.closed_at
      {id, policy.visibility}
    end
  end

  defp sync(id, channel, keys) do
    Req.Test.stub(Providers, fn conn ->
      body =
        case conn.request_path do
          "/gmail/v1/users/me/profile" ->
            %{"historyId" => "1"}

          "/gmail/v1/users/me/messages" ->
            %{"messages" => Enum.map(keys, &%{"id" => &1})}

          "/gmail/v1/users/me/history" ->
            %{
              "historyId" => "2",
              "history" => [%{"messagesAdded" => Enum.map(keys, &%{"message" => %{"id" => &1}})}]
            }

          "/gmail/v1/users/me/messages/moved" when keys == ["new"] ->
            Map.put(gmail("resolved"), "id", "moved")

          "/calendar/v3/calendars/primary/events/moved" ->
            Map.put(meeting("resolved"), "id", "moved")

          "/v1.0/me/mailFolders/inbox/messages/moved" ->
            Map.put(outlook("resolved"), "id", "moved")

          "/v1.0/me/calendar/events/moved" ->
            Map.put(meeting("resolved"), "id", "moved")

          "/gmail/v1/users/me/messages/" <> key ->
            gmail(key)

          "/v1.0/me/mailFolders/inbox/messages/delta" ->
            %{"value" => Enum.map(keys, &outlook/1)}

          "/v1.0/me/mailFolders/sentitems/messages/delta" ->
            %{"value" => []}

          "/calendar/v3/calendars/primary/events" ->
            %{"items" => Enum.map(keys, &meeting/1), "nextSyncToken" => "next"}

          "/v1.0/me/calendarView/delta" ->
            %{"value" => Enum.map(keys, &meeting/1)}
        end

      Req.Test.json(conn, body)
    end)

    assert :ok = perform_job(Job, %{connected_account_id: id, kind: Atom.to_string(channel)})
    assert %{failure: nil, failures: 0} = Sync.status(id)[channel]
    assert is_binary(Sync.cursor(id, channel))
  end

  # Only the provider key changes. The "unseen" fixture has no earlier import.
  defp gmail("unseen"),
    do: Map.put(gmail("backfill"), "id", "unseen") |> Map.put("internalDate", "1700000000000")

  defp gmail("moved"), do: Map.put(gmail("known"), "id", "moved")

  defp gmail(key) do
    %{
      "id" => key,
      "threadId" => "shared-thread",
      "internalDate" => if(key == "new", do: "1797033600000", else: "1796947200000"),
      "snippet" => "Body #{key}",
      "payload" => %{
        "headers" => [
          %{"name" => "From", "value" => "sender@example.test"},
          %{"name" => "To", "value" => @address},
          %{"name" => "Message-ID", "value" => "<#{key}@example.test>"},
          %{"name" => "Subject", "value" => key}
        ]
      }
    }
  end

  defp outlook("unseen"),
    do:
      Map.put(outlook("backfill"), "id", "unseen")
      |> Map.put("receivedDateTime", "2023-01-01T00:00:00Z")

  defp outlook("copy-" <> _ = key), do: Map.put(outlook("known"), "id", key)

  defp outlook(key) when key in ["moved", "other-copy"], do: Map.put(outlook("known"), "id", key)
  defp outlook("no-hint"), do: Map.delete(outlook("moved"), "internetMessageId")
  defp outlook("clarified"), do: Map.put(outlook("resolved"), "id", "moved")

  defp outlook(key) do
    %{
      "id" => key,
      "conversationId" => "shared-thread",
      "receivedDateTime" =>
        if(key == "new", do: "2026-12-12T00:00:00Z", else: "2026-12-11T00:00:00Z"),
      "from" => %{"emailAddress" => %{"address" => "sender@example.test"}},
      "internetMessageId" => "<#{key}@example.test>",
      "subject" => key,
      "body" => %{"content" => "Body #{key}"}
    }
  end

  defp meeting("missing"), do: Map.delete(meeting("unknown"), "id")

  defp meeting("revision"),
    do: Map.put(meeting("known"), "summary", "Updated") |> Map.put("subject", "Updated")

  defp meeting("cancel"),
    do: Map.merge(meeting("known"), %{"status" => "cancelled", "isCancelled" => true})

  defp meeting("later") do
    guest = %{
      "email" => "late@example.test",
      "emailAddress" => %{"address" => "late@example.test"}
    }

    Map.merge(meeting("known"), %{
      "summary" => "Later",
      "subject" => "Later",
      "attendees" => [guest]
    })
  end

  defp meeting("moved"), do: Map.put(meeting("known"), "id", "moved")

  defp meeting(key) do
    %{
      "id" => key,
      "summary" => key,
      "organizer" => %{"email" => @address, "emailAddress" => %{"address" => @address}},
      "subject" => key,
      "iCalUID" => key,
      "iCalUId" => key,
      "start" => %{"dateTime" => "2026-12-20T10:00:00Z"},
      "end" => %{"dateTime" => "2026-12-20T11:00:00Z"}
    }
  end
end

defmodule CrmWeb.CommunicationApiTest do
  use CrmWeb.ApiCase

  alias Crm.Calendar.MeetingsOfRecord
  alias Crm.Contracts.{Calendar, Messages}
  alias Crm.Domain.Values.{Links, MeetingParticipant, MessageParticipant}
  alias EhosContract.{Actor, Key, Store}

  setup do
    tim = member("member-tim")
    ana = member("member-ana")
    company = create(tim, "crm.add_company", %{name: "Airbnb"}, "company_id")

    person =
      create(
        tim,
        "crm.add_person",
        %{emails: %{primary_email: "brian@airbnb.com"}, company_id: company},
        "person_id"
      )

    account =
      create(
        tim,
        "crm.connect_account",
        %{provider: "google", handle: "tim@apple.dev"},
        "connected_account_id"
      )

    %{tim: tim, ana: ana, company: company, person: person, account: account}
  end

  test "the owner configures and disconnects their account, and nobody else may",
       %{tim: tim, ana: ana, account: account} do
    mail = %{
      connected_account_id: account,
      visibility: "subject",
      contact_policy: "sent_and_received",
      exclude_non_professional_emails: true,
      exclude_group_emails: false
    }

    assert %{"rejected" => "only_its_owner"} =
             json_response(command(ana, "crm.configure_mail", mail), 422)

    accepted(command(tim, "crm.configure_mail", mail))

    accepted(
      command(tim, "crm.configure_calendar", %{
        connected_account_id: account,
        visibility: "metadata",
        contact_policy: "as_organizer",
        exclude_private_events: true
      })
    )

    assert [
             %{
               "handle" => "tim@apple.dev",
               "mail_visibility" => "subject",
               "calendar_visibility" => "metadata"
             }
           ] =
             rows(query(tim, "crm.connected_accounts_of_member", %{owner_id: "member-tim"}))

    accepted(command(tim, "crm.disconnect_account", %{connected_account_id: account}))
    assert [] = rows(query(tim, "crm.connected_accounts_of_member", %{owner_id: "member-tim"}))
  end

  test "a member blocks a handle once, and only they unblock it", %{tim: tim, ana: ana} do
    entry = create(tim, "crm.block_handle", %{handle: "@Spam.example"}, "blocklist_entry_id")

    conn = command(tim, "crm.block_handle", %{handle: "@spam.example"}, Ecto.UUID.generate())
    assert %{"rejected" => "blocked_once"} = json_response(conn, 422)

    assert [%{"handle" => "@Spam.example"}] =
             rows(query(tim, "crm.blocklist_of_member", %{owner_id: "member-tim"}))

    assert %{"rejected" => "only_its_blocker"} =
             json_response(command(ana, "crm.unblock_handle", %{blocklist_entry_id: entry}), 422)

    accepted(command(tim, "crm.unblock_handle", %{blocklist_entry_id: entry}))
    assert [] = rows(query(tim, "crm.blocklist_of_member", %{owner_id: "member-tim"}))
  end

  test "an email shows on its person and their company, as much as its account shares",
       %{tim: tim, ana: ana, company: company, person: person, account: account} do
    import_email(account, person)

    assert [%{"message_id" => "message-1", "text" => "Shall we renew?"}] =
             rows(query(ana, "crm.emails_of_record", %{record_id: company}))

    accepted(
      command(tim, "crm.configure_mail", %{
        connected_account_id: account,
        visibility: "metadata",
        contact_policy: "sent",
        exclude_non_professional_emails: true,
        exclude_group_emails: true
      })
    )

    assert [%{"subject" => nil, "text" => nil}] =
             rows(query(ana, "crm.emails_of_record", %{record_id: person}))

    assert [%{"subject" => "Renewal"}] =
             rows(query(tim, "crm.emails_of_record", %{record_id: person}))
  end

  test "a member links a thread to an opportunity and unlinks it", %{
    tim: tim,
    person: person,
    account: account
  } do
    import_email(account, person)
    opportunity = create(tim, "crm.create_opportunity", %{name: "Renewal"}, "opportunity_id")

    accepted(
      command(tim, "crm.link_thread", %{
        message_thread_id: "thread-1",
        opportunity_id: opportunity
      })
    )

    assert [%{"message_id" => "message-1"}] =
             rows(query(tim, "crm.emails_of_record", %{record_id: opportunity}))

    assert [%{"message_thread_id" => "thread-1"}] =
             rows(query(tim, "crm.threads_linked_to_record", %{record_id: opportunity}))

    accepted(
      command(tim, "crm.unlink_thread", %{
        message_thread_id: "thread-1",
        opportunity_id: opportunity
      })
    )

    assert [] = rows(query(tim, "crm.emails_of_record", %{record_id: opportunity}))
  end

  test "a meeting shows on its people, is linked by hand, and leaves when cancelled",
       %{tim: tim, company: company, person: person, account: account} do
    import_meeting(account, person)
    opportunity = create(tim, "crm.create_opportunity", %{name: "Renewal"}, "opportunity_id")

    assert [%{"title" => "Renewal call"}] =
             rows(query(tim, "crm.meetings_of_record", %{record_id: company}))

    accepted(
      command(tim, "crm.link_meeting", %{
        calendar_event_id: "event-1",
        opportunity_id: opportunity
      })
    )

    assert [%{"calendar_event_id" => "event-1"}] =
             rows(query(tim, "crm.meetings_of_record", %{record_id: opportunity}))

    accepted(
      command(tim, "crm.unlink_meeting", %{
        calendar_event_id: "event-1",
        opportunity_id: opportunity
      })
    )

    assert [] = rows(query(tim, "crm.meetings_of_record", %{record_id: opportunity}))

    {:ok, _receipt} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingCanceled{calendar_event_id: "event-1"},
        actor: Actor.system(:calendar_sync)
      )

    assert [] = rows(query(tim, "crm.meetings_of_record", %{record_id: person}))
  end

  test "erasing a correspondent leaves the email without them", %{
    tim: tim,
    person: person,
    account: account
  } do
    import_email(account, person)

    assert {:ok, :erased} =
             EhosContract.erase(:correspondent, "correspondent-brian",
               actor: Actor.system(:mail_sync)
             )

    assert [
             %{
               "subject" => nil,
               "text" => nil,
               "participants" => [%{"handle" => nil, "display_name" => nil}]
             }
           ] =
             rows(query(tim, "crm.emails_of_record", %{record_id: person}))
  end

  for mail <- ~w(metadata subject share_everything), calendar <- ~w(metadata share_everything) do
    test "disconnect retains #{mail} mail and #{calendar} meetings under current grants", ctx do
      import_email(ctx.account, ctx.person)
      import_meeting(ctx.account, ctx.person)
      share(ctx, "subject", "metadata")
      share(ctx, unquote(mail), unquote(calendar))

      for record <- [ctx.company, ctx.person] do
        assert_content(ctx.tim, record, "share_everything", "share_everything")
        assert_content(ctx.ana, record, unquote(mail), unquote(calendar))
      end

      disconnect(ctx)
      connect(ctx.tim)

      opportunity =
        create(ctx.tim, "crm.create_opportunity", %{name: "Renewal"}, "opportunity_id")

      link(ctx.tim, opportunity, "thread-1")

      accepted(
        command(ctx.tim, "crm.link_meeting", %{
          calendar_event_id: "event-1",
          opportunity_id: opportunity
        })
      )

      for record <- [ctx.company, ctx.person, opportunity] do
        assert_content(ctx.ana, record, unquote(mail), unquote(calendar))
        assert_content(ctx.tim, record, "share_everything", "share_everything")
      end

      assert [%{"message_thread_id" => "thread-1"}] = threads(ctx.ana, opportunity)

      accepted(
        command(ctx.tim, "crm.unlink_meeting", %{
          calendar_event_id: "event-1",
          opportunity_id: opportunity
        })
      )

      accepted(
        command(ctx.tim, "crm.unlink_thread", %{
          message_thread_id: "thread-1",
          opportunity_id: opportunity
        })
      )

      assert [] == threads(ctx.ana, opportunity)
      assert [] == meetings(ctx.ana, opportunity)
      assert [] == emails(ctx.ana, opportunity)
    end
  end

  test "only threads with visible mail count, and both query grants are required", ctx do
    import_email(ctx.account, ctx.person)
    disconnect(ctx)
    import_email(ctx.account, ctx.person, "late")
    import_email("unknown", ctx.person, "orphan", "unknown")
    for thread <- ~w(thread-1 unknown empty), do: link(ctx.tim, "deal", thread)
    link(ctx.tim, "other", "thread-1")
    assert [%{"message_id" => "message-1"}] = emails(ctx.ana, "deal")
    assert [%{"message_thread_id" => "thread-1"}] = threads(ctx.ana, "deal")
    only_threads = credential("member-tim", ["crm.threads_linked_to_record"])
    assert [] == threads(only_threads, "deal")
    assert query(only_threads, "crm.emails_of_record", %{record_id: "deal"}).status == 403
    assert query(only_threads, "crm.meetings_of_record", %{record_id: "deal"}).status == 403
    assert [%{"message_id" => "message-1"}] = emails(ctx.tim, "deal")
  end

  test "late and orphan imports cannot hide another connection's new items", ctx do
    other = connect(ctx.tim)
    disconnect(ctx)
    import_meeting(ctx.account, ctx.person)
    import_email(ctx.account, ctx.person)
    import_meeting("unknown", ctx.person, "unknown")
    import_email(other, ctx.person, "valid")
    import_meeting(other, ctx.person, "valid")
    assert [%{"message_id" => "valid", "text" => "Shall we renew?"}] = emails(ctx.ana, ctx.person)

    assert [%{"calendar_event_id" => "valid", "title" => "Renewal call"}] =
             meetings(ctx.ana, ctx.person)
  end

  test "conflicting imports cannot rebind the original item to wider sharing", ctx do
    import_email(ctx.account, ctx.person)
    import_meeting(ctx.account, ctx.person)
    share(ctx, "metadata", "metadata")
    disconnect(ctx)
    other = connect(ctx.tim)
    import_email(other, ctx.person)
    import_meeting(other, ctx.person)
    assert [] == emails(ctx.ana, ctx.person)
    assert [] == meetings(ctx.ana, ctx.person)
  end

  test "a late change cannot replace the last valid meeting or add participants", ctx do
    import_meeting(ctx.account, ctx.person)
    change_meeting("Moved", ctx.person)
    disconnect(ctx)
    change_meeting("Too late", "other")
    assert [] == meetings(ctx.ana, "other")

    accepted(
      command(ctx.tim, "crm.link_meeting", %{calendar_event_id: "event-1", opportunity_id: "deal"})
    )

    assert [%{"title" => "Moved", "participants" => [%{"person_id" => person}]}] =
             meetings(ctx.tim, "deal")

    assert person == ctx.person

    assert {:ok, :erased} =
             EhosContract.erase(:correspondent, "correspondent-tim",
               actor: Actor.system(:calendar_sync)
             )

    assert [%{"title" => nil}] = meetings(ctx.tim, "deal")
  end

  test "a cancellation survives a later change, closure and manual linking", ctx do
    import_meeting(ctx.account, ctx.person)

    {:ok, _} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingCanceled{calendar_event_id: "event-1"},
        actor: Actor.system(:calendar_sync)
      )

    change_meeting("Moved", ctx.person)
    disconnect(ctx)

    accepted(
      command(ctx.tim, "crm.link_meeting", %{calendar_event_id: "event-1", opportunity_id: "deal"})
    )

    assert [] == meetings(ctx.tim, "deal")
    assert [] == meetings(ctx.tim, ctx.person)
  end

  test "erasure still applies after disconnect, including the owner's override", ctx do
    import_email(ctx.account, ctx.person)
    import_meeting(ctx.account, ctx.person)
    disconnect(ctx)

    for id <- ~w(correspondent-brian correspondent-tim) do
      assert {:ok, :erased} =
               EhosContract.erase(:correspondent, id, actor: Actor.system(:mail_sync))
    end

    assert [%{"text" => nil, "participants" => [%{"handle" => nil}]}] =
             emails(ctx.tim, ctx.person)

    assert [
             %{
               "title" => nil,
               "conference_solution" => nil,
               "participants" => [%{"handle" => nil}]
             }
           ] = meetings(ctx.ana, ctx.person)

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "member-tim", actor: Actor.system(:mail_sync))

    assert [] == emails(ctx.tim, ctx.person)
    assert [] == meetings(ctx.ana, ctx.person)
  end

  test "an early link needs an import, and typed meeting access honors current authority", ctx do
    link = %{calendar_event_id: "event-1", opportunity_id: "deal"}
    accepted(command(ctx.tim, "crm.link_meeting", link))
    assert [] == meetings(ctx.tim, "deal")
    import_meeting(ctx.account, ctx.person)
    owner = Actor.credential("member-tim", ["crm.meetings_of_record"])
    peer = Actor.credential("member-ana", ["crm.meetings_of_record"])
    ids = ["event-1", "unknown"]

    assert [%{"title" => "Renewal call"}] = meetings(ctx.ana, ctx.person)
    assert MeetingsOfRecord.access(ids, peer) == %{"event-1" => :everything}
    share(ctx, "metadata", "metadata")
    disconnect(ctx)
    assert MeetingsOfRecord.access(ids, peer) == %{"event-1" => :metadata}
    assert MeetingsOfRecord.access(ids, owner) == %{"event-1" => :everything}
    assert MeetingsOfRecord.access(ids, Actor.credential("member-tim", [])) == %{}
    assert MeetingsOfRecord.access(ids, nil) == %{}

    assert {:ok, :erased} =
             EhosContract.erase(:correspondent, "correspondent-tim",
               actor: Actor.system(:calendar_sync)
             )

    assert MeetingsOfRecord.access(ids, owner) == %{"event-1" => :metadata}

    {:ok, _} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingCanceled{calendar_event_id: "event-1"},
        actor: Actor.system(:calendar_sync)
      )

    assert MeetingsOfRecord.access(ids, owner) == %{}
  end

  test "equal provider identifiers on separate connections retain independent policies", ctx do
    import_email(ctx.account, ctx.person)
    import_meeting(ctx.account, ctx.person)
    share(ctx, "metadata", "metadata")
    disconnect(ctx)
    other = connect(ctx.tim)
    import_email(other, ctx.person, "next", "other")
    import_meeting(other, ctx.person, "next")
    assert [%{"subject" => nil}, %{"text" => "Shall we renew?"}] = emails(ctx.ana, ctx.person)
    assert [%{"title" => nil}, %{"title" => "Renewal call"}] = meetings(ctx.ana, ctx.person)
    share(%{ctx | account: other}, "subject", "metadata")

    assert [%{"subject" => nil}, %{"subject" => "Renewal", "text" => nil}] =
             emails(ctx.ana, ctx.person)

    assert [%{"title" => nil}, %{"title" => nil}] = meetings(ctx.ana, ctx.person)
  end

  test "a projection alone cannot establish an import or change its account", ctx do
    import_email(ctx.account, ctx.person)
    import_meeting(ctx.account, ctx.person)
    other = connect(ctx.tim)
    email = Crm.Messages.EmailsTable.table()
    meeting = Crm.Calendar.MeetingsTable.table()
    row = Crm.ReadModels.get(email, "message-1")
    Crm.ReadModels.put(email, %{row | message_id: "missing"})
    Crm.ReadModels.put(email, %{row | connected_account_id: other})
    row = Crm.ReadModels.get(meeting, "event-1")
    Crm.ReadModels.put(meeting, %{row | calendar_event_id: "missing"})
    Crm.ReadModels.put(meeting, %{row | connected_account_id: other})
    assert [] == emails(ctx.tim, ctx.person)
    assert [] == meetings(ctx.tim, ctx.person)
  end

  test "typed tags cover complete streams including escaped IDs, changes and links", ctx do
    id = "shared:|%id"
    import_email(ctx.account, ctx.person, id)
    import_meeting(ctx.account, ctx.person, id)
    change_meeting("Changed", ctx.person, id)
    link = %{calendar_event_id: id, opportunity_id: "deal"}
    accepted(command(ctx.tim, "crm.link_meeting", link))
    accepted(command(ctx.tim, "crm.unlink_meeting", link))
    disconnect(ctx)
    assert [%{"message_id" => ^id}] = emails(ctx.ana, ctx.person)
    assert [%{"title" => "Changed"}] = meetings(ctx.ana, ctx.person)

    for {unit, field} <- [message: :message_id, calendar_event: :calendar_event_id] do
      events = Store.read_stream(Crm.Repo, Key.stream(unit, [id]))
      types = Enum.map(events, & &1.type)

      assert {^events, _} =
               Store.read_query(Crm.Repo, [%{types: types, tags: [Key.tag(field, id)]}])
    end
  end

  test "mail history uses one bounded event query per hundred messages", ctx do
    for i <- 1..101, do: import_email(ctx.account, ctx.person, "message-#{i}")
    disconnect(ctx)
    ref = make_ref()
    :ok = :telemetry.attach(ref, [:crm, :repo, :query], &__MODULE__.measure/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    assert length(emails(ctx.ana, ctx.person)) == 101
    assert_receive {^ref, 100, bytes}
    assert_receive {^ref, 1, remaining}
    assert bytes > remaining and remaining > 0
    refute_received {^ref, _, _}
  end

  def measure(
        _,
        _,
        %{source: "ehos_contract_events", result: {:ok, %{rows: rows}}, query: query},
        {pid, ref}
      )
      when pid == self() do
    if String.contains?(query, "@>"),
      do: send(pid, {ref, length(rows), :erlang.external_size(rows)})
  end

  def measure(_, _, _, _), do: :ok

  test "retained meeting files need full sharing and the requested file grant even in trash",
       ctx do
    import_meeting(ctx.account, ctx.person, ctx.company)
    company = attach(ctx.tim, :company_id, ctx.company)
    meeting = attach(ctx.tim, :calendar_event_id, ctx.company)
    share(ctx, "metadata", "metadata")
    disconnect(ctx)
    connect(ctx.tim)
    files_only = credential("member-tim", ~w(crm.attachments_of_record crm.find_attachment))

    for trash <- [false, true] do
      if trash do
        for id <- [company, meeting],
            do: accepted(command(ctx.tim, "crm.delete_attachment", %{attachment_id: id}))
      end

      assert Enum.sort(listed(ctx.tim, ctx.company, trash)) == Enum.sort([company, meeting])
      assert found(ctx.tim, meeting)["name"] == "private.pdf"

      for token <- [ctx.ana, files_only] do
        assert listed(token, ctx.company, trash) == [company]
        assert found(token, company)["name"] == "company.pdf"
        assert found(token, meeting) == nil
      end
    end
  end

  test "a saved recording URL becomes indistinguishable from missing after a sharing change",
       ctx do
    import_meeting(ctx.account, ctx.person)
    id = attach(ctx.tim, :calendar_event_id, "event-1")
    grants = ~w(crm.find_attachment crm.meetings_of_record)
    assert response(download(ctx.conn, id, grants), 200) == "protected bytes"
    share(ctx, "metadata", "metadata")
    disconnect(ctx)

    for permissions <- [grants, ["crm.find_attachment"], ["crm.meetings_of_record"]] do
      denied = download(ctx.conn, id, permissions)
      missing = download(ctx.conn, "missing", permissions)
      assert response(denied, 404) == response(missing, 404)
      assert denied.resp_body == "No such file."
      assert get_resp_header(denied, "content-disposition") == []
      assert get_resp_header(denied, "content-type") == get_resp_header(missing, "content-type")
      refute inspect(denied.resp_headers) =~ "private.pdf"
    end
  end

  test "absent, late and canceled meetings cannot authorize files", ctx do
    import_meeting(ctx.account, ctx.person)
    disconnect(ctx)
    import_meeting(ctx.account, ctx.person, "late")

    {:ok, _} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingCanceled{calendar_event_id: "event-1"},
        actor: Actor.system(:calendar_sync)
      )

    EhosContract.Testing.drain()
    assert activity(ctx.tim, ctx.person) == [{"person.added", nil}]

    for target <- ~w(missing late event-1) do
      id = attach(ctx.tim, :calendar_event_id, target)
      assert found(ctx.tim, id) == nil
      assert listed(ctx.tim, target, false) == []
    end
  end

  test "full sharing survives disconnect until organizer erasure", ctx do
    import_meeting(ctx.account, ctx.person)
    id = attach(ctx.tim, :calendar_event_id, "event-1")
    disconnect(ctx)
    assert listed(ctx.ana, "event-1", false) == [id]
    assert found(ctx.ana, id)["name"] == "private.pdf"

    assert {:ok, :erased} =
             EhosContract.erase(:correspondent, "correspondent-tim",
               actor: Actor.system(:calendar_sync)
             )

    assert found(ctx.tim, id) == nil
    assert listed(ctx.ana, "event-1", false) == []
  end

  test "timeline includes only current visible imports and links even with delayed delivery",
       ctx do
    import_email(ctx.account, ctx.person)
    import_meeting(ctx.account, ctx.person)
    share(ctx, "metadata", "metadata")
    disconnect(ctx)
    import_email(ctx.account, ctx.person, "late", "late-thread")
    import_email(ctx.account, ctx.person, "late-in-visible-thread", "thread-1")
    import_meeting(ctx.account, ctx.person, "late")
    for thread <- ~w(thread-1 late-thread), do: link(ctx.tim, "deal", thread)

    for id <- ~w(event-1 late),
        do:
          accepted(
            command(ctx.tim, "crm.link_meeting", %{calendar_event_id: id, opportunity_id: "deal"})
          )

    EhosContract.Testing.drain()

    assert activity(ctx.ana, ctx.person) == [
             {"email.imported", "message-1"},
             {"meeting.imported", "event-1"},
             {"person.added", nil}
           ]

    assert activity(ctx.ana, "deal") == [
             {"meeting.linked", "event-1"},
             {"thread.linked", "thread-1"}
           ]

    basic = credential("member-tim", ["crm.timeline"])
    assert activity(basic, ctx.person) == [{"person.added", nil}]
    assert activity(basic, "deal") == []
    assert activity(credential("member-ana", ~w(crm.timeline crm.emails_of_record)), "deal") == []

    accepted(
      command(ctx.tim, "crm.unlink_thread", %{
        message_thread_id: "thread-1",
        opportunity_id: "deal"
      })
    )

    accepted(
      command(ctx.tim, "crm.unlink_meeting", %{
        calendar_event_id: "event-1",
        opportunity_id: "deal"
      })
    )

    EhosContract.Testing.drain()
    assert activity(ctx.ana, "deal") == []

    assert {:ok, :erased} =
             EhosContract.erase(:workspace_member, "member-tim", actor: Actor.system(:mail_sync))

    assert activity(ctx.ana, ctx.person) == [{"person.added", nil}]
  end

  defp activity(token, record) do
    query(token, "crm.timeline", %{record_id: record})
    |> rows()
    |> Enum.map(&{&1["name"], &1["linked_record_id"]})
    |> Enum.sort()
  end

  defp attach(token, kind, id) do
    {:ok, file} = Crm.Attachments.FileStore.store("protected bytes", "application/pdf")
    name = if kind == :company_id, do: "company.pdf", else: "private.pdf"

    create(
      token,
      "crm.attach_file",
      %{kind => id, file_id: file, name: name, content_type: "application/pdf"},
      "attachment_id"
    )
  end

  defp found(token, id), do: row(query(token, "crm.find_attachment", %{attachment_id: id}))

  defp listed(token, id, trash) do
    query(token, "crm.attachments_of_record", %{record_id: id, in_trash: trash})
    |> rows()
    |> Enum.map(& &1["attachment_id"])
  end

  defp download(conn, id, grants) do
    conn
    |> recycle()
    |> CrmWeb.LiveCase.signed_in("member-ana", grants)
    |> get(~p"/attachments/#{id}")
  end

  defp assert_content(token, id, mail, calendar) do
    [email] = emails(token, id)
    assert email["subject"] == if(mail != "metadata", do: "Renewal")
    assert email["text"] == if(mail == "share_everything", do: "Shall we renew?")
    [meeting] = meetings(token, id)
    assert meeting["title"] == if(calendar == "share_everything", do: "Renewal call")
    assert meeting["description"] == if(calendar == "share_everything", do: "Budget")
    assert meeting["location"] == if(calendar == "share_everything", do: "Office")
    assert meeting["conference_solution"] == if(calendar == "share_everything", do: "Video")

    if calendar == "metadata" do
      assert meeting["conference_link"] == nil
    else
      assert meeting["conference_link"]["primary_link_url"] == "https://example.test/meeting"
    end
  end

  defp emails(token, id), do: rows(query(token, "crm.emails_of_record", %{record_id: id}))
  defp meetings(token, id), do: rows(query(token, "crm.meetings_of_record", %{record_id: id}))

  defp threads(token, id),
    do: rows(query(token, "crm.threads_linked_to_record", %{record_id: id}))

  defp connect(token),
    do:
      create(
        token,
        "crm.connect_account",
        %{provider: "google", handle: "tim@apple.dev"},
        "connected_account_id"
      )

  defp disconnect(ctx),
    do: accepted(command(ctx.tim, "crm.disconnect_account", %{connected_account_id: ctx.account}))

  defp share(ctx, mail, calendar) do
    accepted(
      command(ctx.tim, "crm.configure_mail", %{
        connected_account_id: ctx.account,
        visibility: mail,
        contact_policy: "sent",
        exclude_non_professional_emails: true,
        exclude_group_emails: true
      })
    )

    accepted(
      command(ctx.tim, "crm.configure_calendar", %{
        connected_account_id: ctx.account,
        visibility: calendar,
        contact_policy: "none",
        exclude_private_events: true
      })
    )
  end

  defp link(token, id, thread),
    do:
      accepted(
        command(token, "crm.link_thread", %{message_thread_id: thread, opportunity_id: id})
      )

  defp change_meeting(title, person, id \\ "event-1") do
    {:ok, _} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingChanged{
          calendar_event_id: id,
          organizer_id: "correspondent-tim",
          title: title,
          full_day: false,
          participants: [
            %MeetingParticipant{
              correspondent_id: "correspondent-brian",
              handle: "brian@airbnb.com",
              organizer: false,
              response_status: :accepted,
              person_id: person
            }
          ]
        },
        actor: Actor.system(:calendar_sync)
      )
  end

  defp import_email(account, person, id \\ "message-1", thread \\ "thread-1") do
    {:ok, _receipt} =
      EhosContract.record(
        Messages,
        %Messages.Events.EmailImported{
          message_id: id,
          message_thread_id: thread,
          connected_account_id: account,
          direction: :incoming,
          header_message_id: "<1@airbnb.com>",
          sender_id: "correspondent-brian",
          subject: "Renewal",
          text: "Shall we renew?",
          received_at: ~U[2026-10-01 09:00:00Z],
          participants: [
            %MessageParticipant{
              correspondent_id: "correspondent-brian",
              role: :from,
              handle: "brian@airbnb.com",
              display_name: "Brian",
              person_id: person
            }
          ]
        },
        actor: Actor.system(:mail_sync)
      )
  end

  defp import_meeting(account, person, id \\ "event-1") do
    {:ok, _receipt} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingImported{
          calendar_event_id: id,
          connected_account_id: account,
          organizer_id: "correspondent-tim",
          title: "Renewal call",
          ical_uid: "same-uid",
          description: "Budget",
          location: "Office",
          conference_solution: "Video",
          conference_link: %Links{primary_link_url: "https://example.test/meeting"},
          starts_at: ~U[2026-10-05 15:00:00Z],
          ends_at: ~U[2026-10-05 15:30:00Z],
          full_day: false,
          participants: [
            %MeetingParticipant{
              correspondent_id: "correspondent-brian",
              handle: "brian@airbnb.com",
              organizer: false,
              response_status: :accepted,
              person_id: person
            }
          ]
        },
        actor: Actor.system(:calendar_sync)
      )
  end
end

defmodule CrmWeb.RecordTabsLiveTest do
  use CrmWeb.LiveCase

  alias Crm.Contracts.Messages
  alias Crm.Domain.Values.MessageParticipant
  alias EhosContract.Auth.{Session, Testing}

  setup do
    company = given("crm.add_company", %{name: "Harbor Studio"}, :company_id)

    person =
      given("crm.add_person", %{company_id: company, name: %{first_name: "Sam"}}, :person_id)

    opportunity = given("crm.create_opportunity", %{name: "Spring renewal"}, :opportunity_id)

    %{
      person_id: person,
      opportunity_id: opportunity,
      company: ~p"/companies/#{company}",
      person: ~p"/people/#{person}",
      opportunity: ~p"/opportunities/#{opportunity}"
    }
  end

  for kind <- [:company, :person, :opportunity] do
    describe "#{kind} tabs" do
      setup context do
        %{path: Map.fetch!(context, unquote(kind)), member: signed_in(context.conn)}
      end

      test "a successful empty read shows no emails", %{member: member, path: path} do
        {:ok, view, _} = live(member, path)
        view |> element("#tab-emails") |> render_click()
        assert has_element?(view, "#emails-empty")
      end

      test "a member without email access sees neither a tab nor a false empty state", context do
        member = signed_in(context.conn, "member-ann", without(["crm.emails_of_record"]))
        {:ok, view, _} = live(member, context.path)
        refute has_element?(view, "#tab-emails")
        render_click(view, "tab", %{"tab" => "emails"})
        refute has_element?(view, "#tab-panel-emails")
        refute has_element?(view, "#emails-empty")
      end

      test "refresh retains the shared metadata after disconnect", context do
        account = import_email(context)
        {:ok, view, _} = live(signed_in(context.conn, "member-ann"), context.path)
        view |> element("#tab-emails") |> render_click()
        assert has_element?(view, "#record-emails", "Review proposal")

        given("crm.configure_mail", %{
          connected_account_id: account,
          visibility: "metadata",
          contact_policy: "sent",
          exclude_non_professional_emails: true,
          exclude_group_emails: true
        })

        given("crm.disconnect_account", %{connected_account_id: account})
        view |> element("#tab-emails") |> render_click()
        assert has_element?(view, "#record-emails", "(no subject shared)")
        refute render(view) =~ "Review proposal"
      end

      test "a failed refresh clears emails and retries the same read", context do
        import_email(context)
        {:ok, view, _} = live(context.member, context.path)
        view |> element("#tab-emails") |> render_click()
        assert has_element?(view, "#record-emails", "Review proposal")

        mock_read("crm.emails_of_record", :not_caught_up)
        view |> element("#tab-emails") |> render_click()
        refute has_element?(view, "#record-emails")
        refute has_element?(view, "#emails-empty")
        assert has_element?(view, "#tab-panel-emails [role=alert]")

        view
        |> element("#retry-panel")
        |> render_click(%{"tab" => "notes", "record_id" => "other"})

        assert has_element?(view, "#record-emails", "Review proposal")
        refute has_element?(view, "#retry-panel")
      end

      test "a refused refresh removes previously visible email and its tab", context do
        import_email(context)
        {:ok, view, _} = live(context.member, context.path)
        view |> element("#tab-emails") |> render_click()
        assert has_element?(view, "#record-emails", "Review proposal")
        mock_read("crm.emails_of_record", :outside_scope)
        view |> element("#tab-emails") |> render_click()
        refute has_element?(view, "#tab-emails")
        refute has_element?(view, "#tab-panel-emails")
        assert has_element?(view, "#tab-timeline[aria-selected=true]")
        assert has_element?(view, "#tab-panel-timeline")
        refute render(view) =~ "Review proposal"
        refute has_element?(view, "#retry-panel")
      end

      test "an ended session clears the previous result and offers sign-in", context do
        import_email(context)
        {:ok, view, _} = live(context.member, context.path)
        view |> element("#tab-emails") |> render_click()
        assert has_element?(view, "#record-emails", "Review proposal")
        Testing.sign_out(get_session(context.member, Session.session_key()))
        view |> element("#tab-emails") |> render_click()
        refute has_element?(view, "#record-emails")
        refute has_element?(view, "#emails-empty")
        assert has_element?(view, "#record-tabs a[href='/auth/ehos/sign-in']")
      end
    end
  end

  test "a session that ends before retry cannot restore the previous result", context do
    member = signed_in(context.conn)
    {:ok, view, _} = live(member, context.person)
    mock_read("crm.emails_of_record", :not_caught_up)
    view |> element("#tab-emails") |> render_click()
    Testing.sign_out(get_session(member, Session.session_key()))
    view |> element("#retry-panel") |> render_click()
    refute has_element?(view, "#retry-panel")
    refute has_element?(view, "#emails-empty")
    assert has_element?(view, "#tab-panel-emails a[href='/auth/ehos/sign-in']")
  end

  test "a member with only record access sees no tabs", context do
    member = signed_in(context.conn, "member-ann", ["crm.find_company"])
    {:ok, view, _} = live(member, context.company)
    refute has_element?(view, "#record-tabs")
  end

  test "the first readable tab opens and unavailable sections are omitted", context do
    grants = without(~w(crm.timeline crm.notes_of_record crm.attachments_of_record))
    {:ok, view, _} = live(signed_in(context.conn, "member-ann", grants), context.company)
    refute has_element?(view, "#tab-timeline")
    refute has_element?(view, "#tab-notes")
    refute has_element?(view, "#tab-files")
    assert has_element?(view, "#tab-panel-tasks")
  end

  test "a refusal on the last tab hides the strip", context do
    member = signed_in(context.conn, "member-tim", ["crm.find_company", "crm.timeline"])
    {:ok, view, _} = live(member, context.company)
    mock_read("crm.timeline", :outside_scope)
    view |> element("#tab-timeline") |> render_click()
    refute has_element?(view, "#record-tabs")
  end

  test "a missing meeting does not hide the company's files", context do
    {:ok, view, _} = live(signed_in(context.conn), context.company)

    meeting = %{
      calendar_event_id: Ecto.UUID.generate(),
      title: "Review",
      files_allowed?: true,
      starts_at: ~U[2026-10-01 09:00:00Z],
      participants: []
    }

    mock_meeting(meeting)
    view |> element("#tab-meetings") |> render_click()
    mock_read("crm.attachments_of_record", :not_found)
    view |> element("#meeting-files-#{meeting.calendar_event_id}") |> render_click()
    assert has_element?(view, "#tab-timeline[aria-selected=true]")
    view |> element("#tab-files") |> render_click()
    assert has_element?(view, "#files-empty")
  end

  test "a refused trash refresh selects a readable panel", context do
    {:ok, view, _} = live(signed_in(context.conn), context.company)
    view |> element("#tab-files") |> render_click()
    mock_read("crm.attachments_of_record", :outside_scope)
    view |> element("#files-trash") |> render_click()
    refute has_element?(view, "#tab-files")
    assert has_element?(view, "#tab-timeline[aria-selected=true]")
  end

  test "a failed files read keeps the trash selection and retries without an upload", context do
    {:ok, view, _} = live(signed_in(context.conn), context.company)
    view |> element("#tab-files") |> render_click()
    assert has_element?(view, "#files-empty", "No files yet")
    mock_read("crm.attachments_of_record", :ehos_unavailable)
    view |> element("#files-trash") |> render_click()
    refute has_element?(view, "#files-empty")
    refute has_element?(view, "#upload-form")
    view |> element("#retry-panel") |> render_click()
    assert has_element?(view, "#files-empty", "The trash is empty")
  end

  test "standalone files hide a denied read and its upload controls", context do
    id = given("crm.create_note", %{title: "Brief"}, :note_id)
    member = signed_in(context.conn, "member-ann", without(["crm.attachments_of_record"]))
    {:ok, view, _} = live(member, ~p"/notes/#{id}")
    refute has_element?(view, "#files")
    refute has_element?(view, "#upload-form")
    refute has_element?(view, "#files-empty")
  end

  test "an untitled meeting keeps its own files separate from the record with the same ID", ctx do
    {_, file} = meeting_file(ctx, nil)
    {:ok, view, _} = live(signed_in(ctx.conn), ctx.person)
    view |> element("#tab-files") |> render_click()
    refute has_element?(view, "#file-#{file}")
    render_click(view, "file_action", %{"action" => "delete", "id" => file})
    view |> element("#tab-meetings") |> render_click()
    view |> element("#meeting-files-#{ctx.person_id}") |> render_click()
    assert has_element?(view, "#file-#{file} a", "discussion.pdf")
    view |> element("#delete-file-#{file}") |> render_click()
    view |> element("#files-trash") |> render_click()
    view |> element("#restore-file-#{file}") |> render_click()
    view |> element("#files-trash") |> render_click()
    assert has_element?(view, "#file-#{file}")
  end

  test "metadata hides file navigation and stale meeting buttons cannot reopen the title", ctx do
    {account, _} = meeting_file(ctx, "Private review")
    {:ok, view, _} = live(signed_in(ctx.conn, "peer"), ctx.person)
    view |> element("#tab-meetings") |> render_click()
    assert has_element?(view, "#meeting-files-#{ctx.person_id}")
    restrict(account)
    view |> element("#meeting-files-#{ctx.person_id}") |> render_click()
    refute render(view) =~ "Private review"
    refute has_element?(view, "#files")
    view |> element("#tab-meetings") |> render_click()
    assert has_element?(view, "#meeting-#{ctx.person_id}")
    refute has_element?(view, "#meeting-files-#{ctx.person_id}")
    render_click(view, "meeting_files", %{"id" => ctx.person_id})
    refute has_element?(view, "#upload-form")
    view |> element("#tab-files") |> render_click()
    assert has_element?(view, "#files-empty")
  end

  test "retrying a failed meeting file read cannot revive a restricted panel", ctx do
    {account, _} = meeting_file(ctx, "Private review")
    {:ok, view, _} = live(signed_in(ctx.conn, "peer"), ctx.person)
    view |> element("#tab-meetings") |> render_click()
    view |> element("#meeting-files-#{ctx.person_id}") |> render_click()

    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn _, "crm.attachments_of_record", _ ->
      {:error, :ehos_unavailable}
    end)
    |> Hammox.stub_with(CrmWeb.RecordQueryImpl)

    view |> element("#files-trash") |> render_click()
    refute render(view) =~ "Private review"
    restrict(account)
    view |> element("#retry-panel") |> render_click()
    refute has_element?(view, "#files")
    refute render(view) =~ "Private review"
  end

  test "file list access alone does not render download or change controls", ctx do
    {_, file} = meeting_file(ctx, "Review")
    grants = ~w(crm.find_person crm.meetings_of_record crm.attachments_of_record)
    {:ok, view, _} = live(signed_in(ctx.conn, "peer", grants), ctx.person)
    view |> element("#meeting-files-#{ctx.person_id}") |> render_click()
    assert has_element?(view, "#file-#{file}", "discussion.pdf")
    refute has_element?(view, "#file-#{file} a")
    refute has_element?(view, "#delete-file-#{file}")
    refute has_element?(view, "#upload-form")
    render_click(view, "file_action", %{"id" => file, "action" => "delete"})
    assert has_element?(view, "#file-#{file}")
  end

  for action <- ~w(delete restore destroy upload) do
    test "an open meeting panel rechecks sharing before #{action}", ctx do
      {account, file} = meeting_file(ctx, "Private review")
      trash = unquote(action) in ~w(restore destroy)
      if trash, do: given("crm.delete_attachment", %{attachment_id: file})
      {:ok, view, _} = live(signed_in(ctx.conn, "peer"), ctx.person)
      view |> element("#tab-meetings") |> render_click()
      view |> element("#meeting-files-#{ctx.person_id}") |> render_click()
      if trash, do: view |> element("#files-trash") |> render_click()
      assert has_element?(view, "#file-#{file}")

      if unquote(action) == "upload" do
        upload =
          file_input(view, "#upload-form", :file, [
            %{name: "late.txt", content: "late", type: "text/plain"}
          ])

        render_upload(upload, "late.txt")
      end

      restrict(account)

      if unquote(action) == "upload" do
        view |> form("#upload-form") |> render_submit()
      else
        render_click(view, "file_action", %{"id" => file, "action" => unquote(action)})
      end

      refute render(view) =~ "Private review"
      refute has_element?(view, "#files")
      owner = EhosContract.Actor.credential("member-tim", member_capabilities())

      assert [%{attachment_id: ^file}] =
               CrmWeb.ContractCall.rows(owner, "crm.attachments_of_record", %{
                 record_id: ctx.person_id,
                 in_trash: trash
               })
    end
  end

  defp meeting_file(ctx, title) do
    account =
      given(
        "crm.connect_account",
        %{provider: "google", handle: "tim@example.test"},
        :connected_account_id
      )

    event = %Crm.Contracts.Calendar.Events.MeetingImported{
      calendar_event_id: ctx.person_id,
      connected_account_id: account,
      organizer_id: "organizer",
      title: title,
      full_day: false,
      starts_at: ~U[2026-10-01 09:00:00Z],
      participants: []
    }

    {:ok, _} =
      EhosContract.record(Crm.Contracts.Calendar, event,
        actor: EhosContract.Actor.system(:calendar_sync)
      )

    given("crm.link_meeting", %{calendar_event_id: ctx.person_id, person_id: ctx.person_id})
    {:ok, bytes} = Crm.Attachments.FileStore.store("private", "application/pdf")

    file =
      given(
        "crm.attach_file",
        %{calendar_event_id: ctx.person_id, file_id: bytes, name: "discussion.pdf"},
        :attachment_id
      )

    {account, file}
  end

  defp restrict(account) do
    given("crm.configure_calendar", %{
      connected_account_id: account,
      visibility: "metadata",
      contact_policy: "none",
      exclude_private_events: true
    })

    given("crm.disconnect_account", %{connected_account_id: account})
  end

  defp mock_meeting(meeting) do
    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn _, "crm.meetings_of_record", _ ->
      {:ok, [meeting]}
    end)
    |> Hammox.stub_with(CrmWeb.RecordQueryImpl)
  end

  defp mock_read(query, reason) do
    Hammox.expect(CrmWeb.RecordQueryMock, :read, fn %{subject: "member-tim"},
                                                    ^query,
                                                    %{record_id: _} ->
      {:error, reason}
    end)
    |> Hammox.stub_with(CrmWeb.RecordQueryImpl)
  end

  defp import_email(context) do
    account =
      given(
        "crm.connect_account",
        %{provider: "google", handle: "tim@example.test"},
        :connected_account_id
      )

    event = %Messages.Events.EmailImported{
      message_id: "message-1",
      message_thread_id: "thread-1",
      connected_account_id: account,
      direction: :incoming,
      header_message_id: "<1@example.test>",
      sender_id: "sender",
      subject: "Review proposal",
      received_at: ~U[2026-10-01 09:00:00Z],
      participants: [
        %MessageParticipant{
          correspondent_id: "sender",
          role: :from,
          handle: "sam@example.test",
          person_id: context.person_id
        }
      ]
    }

    {:ok, _} = EhosContract.record(Messages, event, actor: EhosContract.Actor.system(:mail_sync))

    given("crm.link_thread", %{
      message_thread_id: event.message_thread_id,
      opportunity_id: context.opportunity_id
    })

    account
  end
end

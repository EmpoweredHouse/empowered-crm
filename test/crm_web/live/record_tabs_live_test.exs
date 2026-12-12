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

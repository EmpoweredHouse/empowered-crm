defmodule CrmWeb.CommunicationApiTest do
  use CrmWeb.ApiCase

  alias Crm.Contracts.{Calendar, Messages}
  alias Crm.Domain.Values.{MeetingParticipant, MessageParticipant}
  alias EhosContract.Actor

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

  defp import_email(account, person) do
    {:ok, _receipt} =
      EhosContract.record(
        Messages,
        %Messages.Events.EmailImported{
          message_id: "message-1",
          message_thread_id: "thread-1",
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

  defp import_meeting(account, person) do
    {:ok, _receipt} =
      EhosContract.record(
        Calendar,
        %Calendar.Events.MeetingImported{
          calendar_event_id: "event-1",
          connected_account_id: account,
          organizer_id: "correspondent-tim",
          title: "Renewal call",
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
end

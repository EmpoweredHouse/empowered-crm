defmodule Crm.Contracts.Calendar do
  @moduledoc """
  The meetings imported from members' connected calendars: Twenty's CalendarEvent,
  CalendarEventParticipant and CalendarChannelEventAssociation, recorded by the calendar import as
  they are created, changed and cancelled, and its CalendarEventTarget, which members link and
  unlink. A meeting shows on the records of the people it names and their companies; a member
  also links it to a record by hand. A link names exactly one record, and a meeting is linked to
  a record once.

  Every handle and name a meeting carries is its participant's personal data, and what it is
  about (title, description, place, link) its organizer's. A meeting requires a verified import under its
  original account. Disconnect retains its last sharing settings under current grants.
  Metadata excludes conference details.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :communication, id: "crm.calendar"

  aggregate :calendar_event, "Meeting" do
    identity(:calendar_event_id)

    state do
      field(:links, {:list, :string}, default: [])
    end

    invariant(:linked_once, "A meeting is linked to a record once")
    invariant(:only_a_linked_record, "A meeting is unlinked only from a record it is linked to")

    command :link_meeting, "Link a meeting to a record",
      by: :member,
      emits: :linked,
      rejects: [:linked_once, :one_record] do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    command :unlink_meeting, "Unlink a meeting from a record",
      by: :member,
      emits: :unlinked,
      rejects: [:only_a_linked_record, :one_record] do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    event :meeting_imported, "Meeting imported",
      description:
        "After reconnect, skip verified repeats from the same calendar. Keep the original sharing and last valid meeting version at disconnect. " <>
          "A calendar UID alone cannot prove a repeat. Defer ambiguous copies and record confirmed first imports on the same page under the new selection regardless of age.",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider do
      field(:connected_account_id, {:id, :connected_account})
      field(:organizer_id, :id, subject: :correspondent)
      field(:title, :string, optional: true, personal: :organizer_id)
      field(:description, :string, optional: true, personal: :organizer_id)
      field(:location, :string, optional: true, personal: :organizer_id)
      field(:starts_at, :timestamp, optional: true)
      field(:ends_at, :timestamp, optional: true)
      field(:full_day, :boolean)
      field(:ical_uid, :string, optional: true, issued_by: :calendar_provider)
      field(:conference_solution, :string, optional: true)
      field(:conference_link, :links, optional: true, personal: :organizer_id)
      field(:participants, {:list, :meeting_participant})
    end

    event :meeting_changed, "Meeting changed",
      description:
        "Apply changes only to meetings imported in the current connection. A later revision after reconnect leaves the retained snapshot unchanged.",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider do
      field(:organizer_id, :id, subject: :correspondent)
      field(:title, :string, optional: true, personal: :organizer_id)
      field(:description, :string, optional: true, personal: :organizer_id)
      field(:location, :string, optional: true, personal: :organizer_id)
      field(:starts_at, :timestamp, optional: true)
      field(:ends_at, :timestamp, optional: true)
      field(:full_day, :boolean)
      field(:conference_solution, :string, optional: true)
      field(:conference_link, :links, optional: true, personal: :organizer_id)
      field(:participants, {:list, :meeting_participant})
    end

    event(:meeting_canceled, "Meeting cancelled",
      description:
        "Cancel only meetings imported in the current connection. A cancellation after reconnect cannot remove a retained meeting.",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider
    )

    event :linked, "Meeting linked to a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    event :unlinked, "Meeting unlinked from a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end
  end

  read_model :meetings, "Meetings",
    projects: [:meeting_imported, :meeting_changed, :meeting_canceled, :linked, :unlinked] do
    field(:calendar_event_id, {:id, :calendar_event})
    field(:connected_account_id, {:id, :connected_account})
    field(:organizer_id, :id, subject: :correspondent)
    field(:title, :string, optional: true, personal: :organizer_id)
    field(:description, :string, optional: true, personal: :organizer_id)
    field(:location, :string, optional: true, personal: :organizer_id)
    field(:starts_at, :timestamp, optional: true)
    field(:ends_at, :timestamp, optional: true)
    field(:full_day, :boolean)
    field(:conference_solution, :string, optional: true)
    field(:conference_link, :links, optional: true, personal: :organizer_id)
    field(:participants, {:list, :meeting_participant})
    field(:canceled, :boolean)
    field(:company_ids, {:list, :id}, label: "The companies it is linked to by hand")
    field(:person_ids, {:list, :id}, label: "The people it is linked to by hand")
    field(:opportunity_ids, {:list, :id}, label: "The opportunities it is linked to by hand")
  end

  query :meetings_of_record,
        "Shared uncancelled meetings of a record, including retained history, latest first",
        reads: :meetings,
        by: :member do
    param(:record_id, :id, label: "A company, a person or an opportunity")
  end

  scenario "a member links a meeting to an opportunity" do
    command(:link_meeting, %{calendar_event_id: "event-1", opportunity_id: "opportunity-1"})
    expect(:linked, %{opportunity_id: "opportunity-1"})
  end

  scenario "a meeting is not linked to a record twice" do
    given(:linked, %{calendar_event_id: "event-1", opportunity_id: "opportunity-1"})
    command(:link_meeting, %{calendar_event_id: "event-1", opportunity_id: "opportunity-1"})
    rejected(:linked_once)
  end

  scenario "a meeting's link names one record" do
    command(:link_meeting, %{calendar_event_id: "event-1"})
    rejected(:one_record)
  end

  scenario "a member unlinks a meeting from an opportunity" do
    given(:linked, %{calendar_event_id: "event-1", opportunity_id: "opportunity-1"})
    command(:unlink_meeting, %{calendar_event_id: "event-1", opportunity_id: "opportunity-1"})
    expect(:unlinked, %{opportunity_id: "opportunity-1"})
  end

  scenario "a meeting is not unlinked from a record it is not linked to" do
    command(:unlink_meeting, %{calendar_event_id: "event-1", person_id: "person-brian"})
    rejected(:only_a_linked_record)
  end

  scenario "a meeting's unlink names one record" do
    command(:unlink_meeting, %{calendar_event_id: "event-1"})
    rejected(:one_record)
  end

  scenario "the calendar import records a meeting" do
    actor(:calendar_sync)

    record(:meeting_imported, %{
      calendar_event_id: "event-1",
      connected_account_id: "account-1",
      organizer_id: "correspondent-tim",
      title: "Renewal call",
      starts_at: "2026-10-05T15:00:00Z",
      ends_at: "2026-10-05T15:30:00Z",
      full_day: false,
      participants: [
        %{
          correspondent_id: "correspondent-brian",
          handle: "brian@airbnb.com",
          organizer: false,
          response_status: :needs_action
        }
      ]
    })

    expect(:meeting_imported, %{calendar_event_id: "event-1", title: "Renewal call"})
  end

  scenario "the calendar import records a meeting moved to another time" do
    actor(:calendar_sync)

    record(:meeting_changed, %{
      calendar_event_id: "event-1",
      organizer_id: "correspondent-tim",
      title: "Renewal call",
      starts_at: "2026-10-06T15:00:00Z",
      ends_at: "2026-10-06T15:30:00Z",
      full_day: false,
      participants: []
    })

    expect(:meeting_changed, %{starts_at: "2026-10-06T15:00:00Z"})
  end

  scenario "the calendar import records a cancelled meeting" do
    actor(:calendar_sync)
    record(:meeting_canceled, %{calendar_event_id: "event-1"})
    expect(:meeting_canceled, %{calendar_event_id: "event-1"})
  end

  scenario "a meeting without a verified account is unavailable" do
    given(:meeting_imported, %{
      calendar_event_id: "event-1",
      connected_account_id: "account-1",
      organizer_id: "correspondent-tim",
      title: "Renewal call",
      starts_at: "2026-10-05T15:00:00Z",
      ends_at: "2026-10-05T15:30:00Z",
      full_day: false,
      participants: [
        %{
          correspondent_id: "correspondent-brian",
          handle: "brian@airbnb.com",
          organizer: false,
          response_status: :accepted,
          person_id: "person-brian"
        }
      ]
    })

    given(:meeting_imported, %{
      calendar_event_id: "event-2",
      connected_account_id: "account-1",
      organizer_id: "correspondent-tim",
      title: "Dropped",
      full_day: false,
      participants: [
        %{
          correspondent_id: "correspondent-brian",
          handle: "brian@airbnb.com",
          organizer: false,
          response_status: :needs_action,
          person_id: "person-brian"
        }
      ]
    })

    given(:meeting_canceled, %{calendar_event_id: "event-2"})
    query(:meetings_of_record, %{record_id: "person-brian"})
    answers([])
  end
end

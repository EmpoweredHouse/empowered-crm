defmodule Crm.Contracts.Messages do
  @moduledoc """
  The emails imported from members' connected accounts: Twenty's Message, MessageParticipant
  and MessageChannelMessageAssociation, recorded by the mailbox import, and its
  MessageThreadTarget, which members link and unlink. An email shows on the records of the people
  it names and their companies; a member also links a thread to a record by hand. A link names
  exactly one record, and a thread is linked to a record once.

  Every handle and name an email carries is its correspondent's personal data, and the subject
  and the text are its sender's, so erasing a correspondent leaves the email with no trace of
  them. An email requires a verified import under its original account. Disconnect retains
  its last sharing settings. Current mail access is also required to see a linked thread.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :communication, id: "crm.messages"

  aggregate :message, "Email" do
    identity(:message_id)

    event :email_imported, "Email imported",
      description:
        "After reconnect, skip a verified repeat from the same mailbox. Its original sharing at disconnect still applies. " <>
          "On a page with a repeat, a possible copy with a changed key and a confirmed first import, defer only the possible copy. " <>
          "Record the first import under the new selection even for older mail or a reply in the same thread. A thread or Message-ID header alone cannot prove a repeat.",
      recorded_by: :mail_sync,
      depends_on: :mailbox do
      field(:message_thread_id, {:id, :message_thread})
      field(:connected_account_id, {:id, :connected_account})
      field(:direction, :message_direction)
      field(:header_message_id, :string, issued_by: :mailbox)
      field(:sender_id, :id, subject: :correspondent)
      field(:subject, :string, optional: true, personal: :sender_id)
      field(:text, :string, optional: true, personal: :sender_id)
      field(:received_at, :timestamp)
      field(:participants, {:list, :message_participant})
    end
  end

  aggregate :message_thread, "Thread" do
    identity(:message_thread_id)

    state do
      field(:links, {:list, :string}, default: [])
    end

    invariant(:linked_once, "A thread is linked to a record once")
    invariant(:only_a_linked_record, "A thread is unlinked only from a record it is linked to")

    command :link_thread, "Link a thread to a record",
      by: :member,
      emits: :linked,
      rejects: [:linked_once, :one_record] do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    command :unlink_thread, "Unlink a thread from a record",
      by: :member,
      emits: :unlinked,
      rejects: [:only_a_linked_record, :one_record] do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
      constraint(:one_record, "A link names one record: a company, a person or an opportunity")
    end

    event :linked, "Thread linked to a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end

    event :unlinked, "Thread unlinked from a record" do
      field(:company_id, {:id, :company}, optional: true)
      field(:person_id, {:id, :person}, optional: true)
      field(:opportunity_id, {:id, :opportunity}, optional: true)
    end
  end

  read_model :emails, "Emails", projects: :email_imported do
    field(:message_id, {:id, :message})
    field(:message_thread_id, {:id, :message_thread})
    field(:connected_account_id, {:id, :connected_account})
    field(:direction, :message_direction)
    field(:sender_id, :id, subject: :correspondent)
    field(:subject, :string, optional: true, personal: :sender_id)
    field(:text, :string, optional: true, personal: :sender_id)
    field(:received_at, :timestamp)
    field(:participants, {:list, :message_participant})
  end

  read_model :thread_links, "Threads linked by hand", projects: [:linked, :unlinked] do
    field(:message_thread_id, {:id, :message_thread})
    field(:company_ids, {:list, :id}, label: "The companies it is linked to")
    field(:person_ids, {:list, :id}, label: "The people it is linked to")
    field(:opportunity_ids, {:list, :id}, label: "The opportunities it is linked to")
  end

  query :emails_of_record, "Shared emails of a record, including retained history, newest first",
    reads: :emails,
    by: :member do
    param(:record_id, :id, label: "A company, a person or an opportunity")
  end

  query :threads_linked_to_record, "Threads linked to a record with at least one visible email",
    reads: :thread_links,
    by: :member do
    param(:record_id, :id, label: "A company, a person or an opportunity")
  end

  scenario "a member links a thread to an opportunity" do
    command(:link_thread, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})
    expect(:linked, %{opportunity_id: "opportunity-1"})
  end

  scenario "a thread is not linked to a record twice" do
    given(:linked, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})
    command(:link_thread, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})
    rejected(:linked_once)
  end

  scenario "a thread's link names one record" do
    command(:link_thread, %{message_thread_id: "thread-1"})
    rejected(:one_record)
  end

  scenario "a member unlinks a thread from an opportunity" do
    given(:linked, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})
    command(:unlink_thread, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})
    expect(:unlinked, %{opportunity_id: "opportunity-1"})
  end

  scenario "a thread is not unlinked from a record it is not linked to" do
    command(:unlink_thread, %{message_thread_id: "thread-1", company_id: "company-airbnb"})
    rejected(:only_a_linked_record)
  end

  scenario "a thread's unlink names one record" do
    given(:linked, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})

    command(:unlink_thread, %{
      message_thread_id: "thread-1",
      opportunity_id: "opportunity-1",
      company_id: "company-airbnb"
    })

    rejected(:one_record)
  end

  scenario "the mailbox import records an email" do
    actor(:mail_sync)

    record(:email_imported, %{
      message_id: "message-1",
      message_thread_id: "thread-1",
      connected_account_id: "account-1",
      direction: :incoming,
      header_message_id: "<1@airbnb.com>",
      sender_id: "correspondent-brian",
      subject: "Renewal",
      received_at: "2026-10-01T09:00:00Z",
      participants: [
        %{correspondent_id: "correspondent-brian", role: :from, handle: "brian@airbnb.com"}
      ]
    })

    expect(:email_imported, %{message_id: "message-1", direction: :incoming})
  end

  scenario "an email without a verified account is unavailable" do
    given(:email_imported, %{
      message_id: "message-1",
      message_thread_id: "thread-1",
      connected_account_id: "account-1",
      direction: :incoming,
      header_message_id: "<1@airbnb.com>",
      sender_id: "correspondent-brian",
      subject: "Renewal",
      received_at: "2026-10-01T09:00:00Z",
      participants: [
        %{
          correspondent_id: "correspondent-brian",
          role: :from,
          handle: "brian@airbnb.com",
          person_id: "person-brian"
        }
      ]
    })

    given(:email_imported, %{
      message_id: "message-2",
      message_thread_id: "thread-2",
      connected_account_id: "account-1",
      direction: :incoming,
      header_message_id: "<2@stripe.com>",
      sender_id: "correspondent-patrick",
      received_at: "2026-10-02T09:00:00Z",
      participants: []
    })

    query(:emails_of_record, %{record_id: "person-brian"})
    answers([])
  end

  scenario "links without visible mail reveal no threads" do
    given(:linked, %{message_thread_id: "thread-1", opportunity_id: "opportunity-1"})
    given(:linked, %{message_thread_id: "thread-2", opportunity_id: "opportunity-2"})
    query(:threads_linked_to_record, %{record_id: "opportunity-1"})
    answers([])
  end
end

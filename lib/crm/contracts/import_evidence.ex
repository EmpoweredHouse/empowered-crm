defmodule Crm.Contracts.ImportEvidence do
  @moduledoc """
  Evidence for last contact belongs to one channel and one fresh, host-assigned
  import attempt. Each observation identifies the exact source event seen on that
  connection. A retry must observe the revision again, even when it is unchanged.
  An empty completion confirms nothing from an earlier attempt.

  The importer checks the source, connection, owner, credential generation and
  cursor under the append lock. It records each observation with its source batch.
  After all passes succeed it verifies the count and digest of canonical opaque
  references and closes the attempt once, together with the final cursor update.
  The lifecycle reports late recordings. The importer must prevent them.

  The private projection keys each row by the observation's global log position.
  Set only message_id for mail or calendar_event_id for calendar. Resolve the
  observation and its optional completion at their exact log positions. Require
  matching channel, attempt, connection, owner, count and digest. Verify the source
  for that connection and owner. Check the item and revision against the
  observation. Ignore observations after the first completion.

  For each connection, channel and typed item, use the greatest completed revision
  position, breaking ties by latest completion position. A replacement supersedes
  even if ineligible. Cancellation excludes the meeting immediately. Recover that
  exact revision and check current access, frozen sharing, erasure and active links
  before selection. Drop the owner's rows on erasure and never rebuild them from
  erased references. Prior imports without evidence remain unverified.
  """

  use EhosContract.Contract,
    domain: Crm.Domain,
    context: :communication,
    id: "crm.import_evidence"

  @manifest """
  Count observations (same channel, attempt, connection, owner) before first completion
  once per global position. Ignore later ones. manifest_digest: lowercase hex SHA-256 of
  entries concatenated by ascending position (empty if none). Entry: byte 1 mail
  or 2 calendar, then attempt_id, connected_account_id, item ID (each raw UTF-8 prefixed by
  uint32 byte length), then uint64 revision_position. Big-endian.
  """

  aggregate :mail_import_attempt, "Mail import attempt" do
    identity(:attempt_id)

    lifecycle do
      status(:observing, "Observing revisions")
      status(:completed, "Completed", final: true)
      initial(:observing, on: :mail_revision_observed)
      initial(:completed, on: :mail_import_completed)
      transition(:observing, :mail_revision_observed, :observing)
      transition(:observing, :mail_import_completed, :completed)
    end

    event :mail_revision_observed, "Message revision observed",
      source: "GRO-247",
      recorded_by: :mail_sync,
      depends_on: :mailbox,
      description:
        "revision_position is the global log position of email_imported for this message and connection. " <>
          "Use normal inbound Gmail acceptance time or the Outlook receipt or send time for the direction. " <>
          "Unreliable migrations, outgoing Gmail without independent verification, missing, contradictory, invalid, future or fallback times leave the exchange unknown." do
      field(:connected_account_id, {:id, :connected_account})
      field(:owner_id, :id, subject: :workspace_member)
      field(:message_id, {:id, :message})
      field(:revision_position, :integer, personal: :owner_id)
      field(:sender_id, :id, subject: :correspondent)
      field(:direction, :message_direction, personal: :sender_id)
      field(:provenance, :exchange_provenance, personal: :sender_id)
      field(:exchanged_at, :timestamp, optional: true, personal: :sender_id)
    end

    event :mail_import_completed, "Mail import completed",
      source: "GRO-247",
      recorded_by: :mail_sync,
      depends_on: :mailbox,
      description:
        "verified_source_position: global log position of mail_source_verified. " <> @manifest do
      field(:connected_account_id, {:id, :connected_account})
      field(:owner_id, :id, subject: :workspace_member)
      field(:verified_source_position, :integer, personal: :owner_id)
      field(:observation_count, :integer, personal: :owner_id)
      field(:manifest_digest, :string, personal: :owner_id)
    end
  end

  aggregate :calendar_import_attempt, "Calendar import attempt" do
    identity(:attempt_id)

    lifecycle do
      status(:observing, "Observing revisions")
      status(:completed, "Completed", final: true)
      initial(:observing, on: :calendar_revision_observed)
      initial(:completed, on: :calendar_import_completed)
      transition(:observing, :calendar_revision_observed, :observing)
      transition(:observing, :calendar_import_completed, :completed)
    end

    event :calendar_revision_observed, "Meeting revision observed",
      source: "GRO-247",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider,
      description:
        "revision_position is the global log position of meeting_imported, meeting_changed or meeting_canceled for this meeting and connection. " <>
          "Only a valid, unambiguous timed meeting qualifies at its scheduled end. " <>
          "Exclude all-day, future and canceled meetings. No attendance is inferred." do
      field(:connected_account_id, {:id, :connected_account})
      field(:owner_id, :id, subject: :workspace_member)
      field(:calendar_event_id, {:id, :calendar_event})
      field(:revision_position, :integer, personal: :owner_id)
    end

    event :calendar_import_completed, "Calendar import completed",
      source: "GRO-247",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider,
      description:
        "verified_source_position: global log position of calendar_source_verified. " <> @manifest do
      field(:connected_account_id, {:id, :connected_account})
      field(:owner_id, :id, subject: :workspace_member)
      field(:verified_source_position, :integer, personal: :owner_id)
      field(:observation_count, :integer, personal: :owner_id)
      field(:manifest_digest, :string, personal: :owner_id)
    end
  end

  read_model :import_eligibility, "Completed import evidence by revision",
    source: "GRO-247",
    delivery: :at_least_once,
    table: "import_eligibility",
    key: :observation_position,
    projects: [
      :mail_revision_observed,
      :mail_import_completed,
      :calendar_revision_observed,
      :calendar_import_completed
    ] do
    field(:connected_account_id, {:id, :connected_account})
    field(:attempt_id, :id)
    field(:channel, {:enum, [:mail, :calendar]})
    field(:message_id, {:id, :message}, optional: true)
    field(:calendar_event_id, {:id, :calendar_event}, optional: true)
    field(:owner_id, :id, subject: :workspace_member)
    field(:revision_position, :integer, personal: :owner_id)
    field(:observation_position, :integer, label: "Global log position of this observation")

    field(:completion_position, :integer,
      optional: true,
      label: "Global log position of the matching completion"
    )
  end

  scenario "Gmail verifies the receipt of an incoming message", actor: :mail_sync do
    record(:mail_revision_observed, %{
      attempt_id: "mail-1",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      message_id: "message-1",
      revision_position: 14,
      sender_id: "sender-1",
      direction: :incoming,
      provenance: :gmail_internal_date,
      exchanged_at: "2026-12-10T11:00:00Z"
    })

    expect(:mail_revision_observed, %{revision_position: 14, provenance: :gmail_internal_date})
  end

  scenario "outgoing Gmail without a verified send time stays unknown", actor: :mail_sync do
    record(:mail_revision_observed, %{
      attempt_id: "mail-2",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      message_id: "message-2",
      revision_position: 16,
      sender_id: "sender-2",
      direction: :outgoing,
      provenance: :unknown
    })

    expect(:mail_revision_observed, %{direction: :outgoing, provenance: :unknown})
  end

  scenario "Outlook uses receipt time for incoming mail", actor: :mail_sync do
    record(:mail_revision_observed, %{
      attempt_id: "mail-4",
      connected_account_id: "account-2",
      owner_id: "owner-2",
      message_id: "message-3",
      revision_position: 23,
      sender_id: "sender-3",
      direction: :incoming,
      provenance: :outlook_received_date_time,
      exchanged_at: "2026-12-10T12:00:00Z"
    })

    expect(:mail_revision_observed, %{
      direction: :incoming,
      provenance: :outlook_received_date_time
    })
  end

  scenario "contradictory Outlook dates leave the exchange unknown", actor: :mail_sync do
    record(:mail_revision_observed, %{
      attempt_id: "mail-6",
      connected_account_id: "account-2",
      owner_id: "owner-2",
      message_id: "message-4",
      revision_position: 25,
      sender_id: "sender-4",
      direction: :outgoing,
      provenance: :unknown
    })

    expect(:mail_revision_observed, %{provenance: :unknown, exchanged_at: nil})
  end

  scenario "an empty mail retry completes with no observations", actor: :mail_sync do
    record(:mail_import_completed, %{
      attempt_id: "mail-3",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      verified_source_position: 3,
      observation_count: 0,
      manifest_digest: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    })

    expect(:mail_import_completed, %{attempt_id: "mail-3", observation_count: 0})
  end

  scenario "mail completion follows observation order even when revisions run backwards",
    actor: :mail_sync do
    given(:mail_revision_observed, %{
      attempt_id: "mail-5",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      message_id: "message-2",
      revision_position: 16,
      sender_id: "sender-2",
      direction: :outgoing,
      provenance: :unknown
    })

    given(:mail_revision_observed, %{
      attempt_id: "mail-5",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      message_id: "message-1",
      revision_position: 14,
      sender_id: "sender-1",
      direction: :incoming,
      provenance: :gmail_internal_date,
      exchanged_at: "2026-12-10T11:00:00Z"
    })

    record(:mail_import_completed, %{
      attempt_id: "mail-5",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      verified_source_position: 3,
      observation_count: 2,
      manifest_digest: "e8913a807d3f6a8ac5e1c23f91a4452451d0db7374c0ee6cb7de0ceb2b79adf5"
    })

    expect(:mail_import_completed, %{attempt_id: "mail-5", observation_count: 2})
  end

  scenario "a calendar retry observes the same meeting revision", actor: :calendar_sync do
    given(:calendar_revision_observed, %{
      attempt_id: "calendar-1",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      calendar_event_id: "meeting-1",
      revision_position: 21
    })

    record(:calendar_revision_observed, %{
      attempt_id: "calendar-2",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      calendar_event_id: "meeting-1",
      revision_position: 21
    })

    expect(:calendar_revision_observed, %{calendar_event_id: "meeting-1", revision_position: 21})
  end

  scenario "calendar sync completes its own manifest", actor: :calendar_sync do
    given(:calendar_revision_observed, %{
      attempt_id: "calendar-2",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      calendar_event_id: "meeting-1",
      revision_position: 21
    })

    record(:calendar_import_completed, %{
      attempt_id: "calendar-2",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      verified_source_position: 4,
      observation_count: 1,
      manifest_digest: "76fc3cdb606bc410e2ab741adf1985eeb80b70d1ff35724fe00cbff5c53120cc"
    })

    expect(:calendar_import_completed, %{verified_source_position: 4, observation_count: 1})
  end
end

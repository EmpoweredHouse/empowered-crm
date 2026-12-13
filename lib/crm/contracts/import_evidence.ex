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

  The private projection indexes references in log order. Only a matching completion
  replaces prior evidence, even when the new revision no longer qualifies. A
  cancellation excludes the meeting immediately. Readers recover the exact revision
  and check current access, frozen sharing, erasure and active links before selection.
  Prior imports without evidence remain unverified.
  """

  use EhosContract.Contract,
    domain: Crm.Domain,
    context: :communication,
    id: "crm.import_evidence"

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
        "Use normal inbound Gmail acceptance time or the Outlook receipt or send time for the direction. " <>
          "Unreliable migrations, outgoing Gmail without independent verification, missing, invalid, future or fallback times leave the exchange unknown." do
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
      depends_on: :mailbox do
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
        "Refer to the precise import, change or cancellation. Only a valid, unambiguous timed meeting qualifies at its scheduled end. " <>
          "Exclude all-day, future and canceled meetings. No attendance is inferred." do
      field(:connected_account_id, {:id, :connected_account})
      field(:owner_id, :id, subject: :workspace_member)
      field(:calendar_event_id, {:id, :calendar_event})
      field(:revision_position, :integer, personal: :owner_id)
    end

    event :calendar_import_completed, "Calendar import completed",
      source: "GRO-247",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider do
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
    projects: [
      :mail_revision_observed,
      :mail_import_completed,
      :calendar_revision_observed,
      :calendar_import_completed
    ] do
    field(:connected_account_id, {:id, :connected_account})
    field(:attempt_id, :id)
    field(:observation_position, :integer)
    field(:completion_position, :integer, optional: true)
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

  scenario "a calendar retry observes the same meeting revision", actor: :calendar_sync do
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
    record(:calendar_import_completed, %{
      attempt_id: "calendar-2",
      connected_account_id: "account-1",
      owner_id: "owner-1",
      verified_source_position: 4,
      observation_count: 1,
      manifest_digest: "4157d143a1f09251d6daf3b3e84490731b14a59fabb726bf02f5230a77214d92"
    })

    expect(:calendar_import_completed, %{verified_source_position: 4, observation_count: 1})
  end
end

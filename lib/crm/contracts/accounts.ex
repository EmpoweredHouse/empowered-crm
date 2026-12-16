defmodule Crm.Contracts.Accounts do
  @moduledoc """
  The mailboxes and calendars members connect, and the addresses they never import from:
  Twenty's ConnectedAccount with its MessageChannel and CalendarChannel settings, and its
  Blocklist. A member connects an account of their own, says how much of what it imports other
  members see and whose emails and meetings create people, and disconnects it; only the member
  who connected an account changes it. A member blocks a handle once, and only they unblock it.

  Disconnect stops mail and calendar sync. Imported history keeps the sharing in force at
  disconnect, subject to current grants and erasure.

  A connection alone uses the original channel defaults. Before first sync, the OAuth
  flow records the member's choices with configure_mail and configure_calendar.

  Each channel binds the connection once to the owner's verified provider, issuer
  (including tenant where applicable) and stable mailbox or calendar identifier.
  Reauthorization must match that binding. An address or a profile alone cannot
  establish continuity. Missing, erased or conflicting evidence proves neither
  continuity nor a different source. Legacy connections keep their own history.

  On reconnect, check each item against all earlier periods for that owner and
  source before creating contacts or recording imports. A repeat needs stable item
  identity and a verified original import within its connection period. Skip it even
  when the new sharing is narrower. Defer ambiguous items for retry without sharing
  them. Continue with confirmed first imports and independent sources on the same run.

  Last contact uses one snapshot of current list and find permissions, channel and
  applicable thread grants, frozen sharing and erasure. Refuse unsupported scopes.
  Each exchange needs an active association of the requested kind and a matching
  customer participant. For a company, that participant must be a current person
  the viewer may see at that company. A manual link alone never qualifies.

  Verify each import manifest before narrowing it. Within each connection and item,
  take the greatest completed source revision, breaking ties by latest completion.
  A completed replacement without a date still supersedes an earlier dated revision.
  A failed change preserves earlier completed evidence only while still permitted.
  Cancellation suppresses immediately. Empty retries confirm nothing.

  Take the latest eligible UTC instant across direct mail and ended timed meetings.
  The customer must send incoming mail or be a direct recipient of outgoing mail.
  Exclude CRM campaigns. Imports cannot reliably identify all external bulk mail.
  Gmail inbound acceptance can reflect migration and outbound time is unknown.
  Outlook uses receipt for incoming and send for outgoing. A valid meeting contributes
  its scheduled end without implying attendance. Exclude all-day, ambiguous, cancelled
  and future meetings. Never guess a missing time or use a fallback or future date.

  Freshness describes only the viewer's authorized imports, independent of contact age.
  Current means verified complete at the last successful sync with no outstanding work.
  Known failures or incomplete coverage, including pending or parked retries, are stale.
  Coverage is unavailable when only shared or retained sources exist, authority is
  missing or projection state is unverified. Keep unaffected evidence usable during lag.
  Never expose source details, accounts, failure reasons or another member's health.
  Keep this query out of dashboard discovery. Any ordering, filtering, grouping or
  totals based on last contact require the same access checks.

  The provider's tokens never enter the log: signing in to the provider is the application's
  own code, and an account here is what the business agreed about it.
  """

  use EhosContract.Contract, domain: Crm.Domain, context: :communication, id: "crm.accounts"

  aggregate :connected_account, "Connected account" do
    identity(:connected_account_id, generated: :uuid)

    lifecycle do
      status(:connected, "Connected")
      status(:disconnected, "Disconnected", final: true)
      initial(:connected, on: :connected)
      transition(:connected, :disconnected, :disconnected)
    end

    state do
      field(:owner_id, :id, optional: true)
    end

    invariant(:only_its_owner, "Only the member who connected an account changes it")
    invariant(:only_a_connected_account, "A disconnected account is not changed")

    command :connect_account, "Connect a mailbox and calendar",
      by: :member,
      creates: true,
      emits: :connected,
      rejects: :supported_provider do
      field(:provider, :provider)
      field(:handle, :string)
      field(:owner_id, :id, supplied_by: :host, label: "The member who connects it")

      # IMAP, SMTP and CalDAV stay in the enum for what Twenty's model names, and are not
      # connected: each company's own servers would be hosts the application calls out to.
      constraint(:supported_provider, "An account is connected at Google or Microsoft")
    end

    command :configure_mail, "Say what others see of a mailbox's emails, and whose create people",
      by: :member,
      emits: :mail_settings_changed,
      rejects: [:only_its_owner, :only_a_connected_account],
      from: :connected,
      or_rejects: :only_a_connected_account do
      field(:visibility, :mail_visibility)
      field(:contact_policy, :mail_contact_policy)
      field(:exclude_non_professional_emails, :boolean)
      field(:exclude_group_emails, :boolean)
      actor_is(:owner_id, or_rejects: :only_its_owner)
    end

    command :configure_calendar,
            "Say what others see of a calendar's meetings, and whose create people",
            by: :member,
            emits: :calendar_settings_changed,
            rejects: [:only_its_owner, :only_a_connected_account],
            from: :connected,
            or_rejects: :only_a_connected_account do
      field(:visibility, :calendar_visibility)
      field(:contact_policy, :calendar_contact_policy)
      field(:exclude_private_events, :boolean)
      actor_is(:owner_id, or_rejects: :only_its_owner)
    end

    command :disconnect_account,
            "Stop mail and calendar sync and retain imported history under its existing sharing",
            by: :member,
            emits: :disconnected,
            rejects: [:only_its_owner, :only_a_connected_account],
            from: :connected,
            or_rejects: :only_a_connected_account do
      actor_is(:owner_id, or_rejects: :only_its_owner)
    end

    event :connected, "Account connected" do
      field(:owner_id, :id, subject: :workspace_member)
      field(:provider, :provider)
      field(:handle, :string, personal: :owner_id)
    end

    event :mail_settings_changed, "Mail settings changed" do
      field(:visibility, :mail_visibility)
      field(:contact_policy, :mail_contact_policy)
      field(:exclude_non_professional_emails, :boolean)
      field(:exclude_group_emails, :boolean)
    end

    event :calendar_settings_changed, "Calendar settings changed" do
      field(:visibility, :calendar_visibility)
      field(:contact_policy, :calendar_contact_policy)
      field(:exclude_private_events, :boolean)
    end

    event(:disconnected, "Account disconnected")
  end

  aggregate :verified_mailbox, "Verified mailbox for a connection" do
    identity(connected_account_id: {:id, :connected_account})

    lifecycle do
      status(:verified, "Verified", final: true)
      initial(:verified, on: :mail_source_verified)
    end

    event :mail_source_verified, "Mailbox verified for this connection",
      source: "GRO-231",
      recorded_by: :mail_sync,
      depends_on: :mailbox do
      field(:owner_id, :id, subject: :workspace_member)
      field(:provider, :provider)
      field(:issuer, :string, personal: :owner_id, issued_by: :mailbox)

      field(:resource_id, :string,
        personal: :owner_id,
        issued_by: :mailbox,
        label: "Stable mailbox identifier"
      )
    end
  end

  aggregate :verified_calendar, "Verified calendar for a connection" do
    identity(connected_account_id: {:id, :connected_account})

    lifecycle do
      status(:verified, "Verified", final: true)
      initial(:verified, on: :calendar_source_verified)
    end

    event :calendar_source_verified, "Calendar verified for this connection",
      source: "GRO-231",
      recorded_by: :calendar_sync,
      depends_on: :calendar_provider do
      field(:owner_id, :id, subject: :workspace_member)
      field(:provider, :provider)
      field(:issuer, :string, personal: :owner_id, issued_by: :calendar_provider)

      field(:resource_id, :string,
        personal: :owner_id,
        issued_by: :calendar_provider,
        label: "Stable calendar identifier"
      )
    end
  end

  aggregate :blocklist_entry, "Blocklist entry" do
    identity(:blocklist_entry_id, generated: :uuid)

    lifecycle do
      status(:blocked, "Blocked")
      status(:unblocked, "Unblocked", final: true)
      initial(:blocked, on: :handle_blocked)
      transition(:blocked, :handle_unblocked, :unblocked)
    end

    state do
      field(:owner_id, :id, optional: true)
    end

    invariant(:blocked_once, "A member blocks a handle once")
    invariant(:only_its_blocker, "Only the member who blocked a handle unblocks it")
    invariant(:only_a_blocked_handle, "A handle is unblocked once")

    command :block_handle, "Never import from an address or a domain",
      by: :member,
      creates: true,
      emits: :handle_blocked,
      rejects: :blocked_once do
      field(:handle, :handle)
      field(:owner_id, :id, supplied_by: :host, label: "The member who blocks it")
      field(:already_blocked, :boolean, supplied_by: :host)
    end

    command :unblock_handle, "Import from an address or a domain again",
      by: :member,
      emits: :handle_unblocked,
      rejects: [:only_its_blocker, :only_a_blocked_handle],
      from: :blocked,
      or_rejects: :only_a_blocked_handle do
      actor_is(:owner_id, or_rejects: :only_its_blocker)
    end

    event :handle_blocked, "Handle blocked" do
      field(:owner_id, :id, subject: :workspace_member)
      field(:handle, :handle)
    end

    event(:handle_unblocked, "Handle unblocked")
  end

  # The provider's tokens are outside the log (`Crm.Accounts.Tokens`), and go with the account.
  effect(:forget_tokens, "Forget a disconnected account's provider tokens",
    handles: :disconnected,
    delivery: :in_transaction
  )

  read_model :connected_accounts, "Connected accounts",
    projects: [:connected, :mail_settings_changed, :calendar_settings_changed, :disconnected] do
    field(:connected_account_id, {:id, :connected_account})
    field(:owner_id, :id, subject: :workspace_member)
    field(:provider, :provider)
    field(:handle, :string, optional: true, personal: :owner_id)
    field(:mail_visibility, :mail_visibility)
    field(:mail_contact_policy, :mail_contact_policy)
    field(:exclude_non_professional_emails, :boolean)
    field(:exclude_group_emails, :boolean)
    field(:calendar_visibility, :calendar_visibility)
    field(:calendar_contact_policy, :calendar_contact_policy)
    field(:exclude_private_events, :boolean)
    field(:connected_at, :timestamp)
  end

  read_model :blocklist, "Blocklist", projects: [:handle_blocked, :handle_unblocked] do
    field(:blocklist_entry_id, {:id, :blocklist_entry})
    field(:owner_id, :id)
    field(:handle, :handle)
    field(:blocked_at, :timestamp)
  end

  read_model :last_contact_rows, "Last visible contact and import freshness", projects: [] do
    field(:record_id, :id)
    field(:last_contact_at, :timestamp, optional: true)
    field(:freshness, {:enum, [:current, :stale, :unavailable]})
  end

  query :last_contacts, "Last visible contact for companies or people",
    reads: :last_contact_rows,
    by: :member,
    source: "GRO-76 v1",
    description: """
    Accept 1–100 distinct IDs of one kind. Return only permitted active records.
    Require current directory, channel and applicable thread access, a typed association
    and a matching current participant. A link alone is insufficient.
    Use the latest completed revision per item and connection to find the
    latest visible direct email or ended meeting. Leave the time empty without reliable
    evidence. Report the viewer's own import freshness separately.
    """ do
    param(:kind, {:enum, [:company, :person]})
    param(:record_ids, {:list, :id}, label: "1–100 distinct IDs, repeating record_ids in GET")
  end

  query :connected_accounts_of_member, "A member's connected accounts",
    reads: :connected_accounts,
    by: :member do
    param(:owner_id, :id)
  end

  query :blocklist_of_member, "The handles a member blocked", reads: :blocklist, by: :member do
    param(:owner_id, :id)
  end

  scenario "a member connects their mailbox" do
    command(:connect_account, %{
      provider: :google,
      handle: "tim@apple.dev",
      owner_id: "member-tim"
    })

    expect(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})
  end

  scenario "mail sync verifies the owner's mailbox" do
    actor(:mail_sync)

    record(:mail_source_verified, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :microsoft,
      issuer: "tenant-1",
      resource_id: "mailbox-1"
    })

    expect(:mail_source_verified, %{connected_account_id: "account-1", resource_id: "mailbox-1"})
  end

  scenario "calendar sync verifies the calendar independently of the mailbox" do
    actor(:calendar_sync)

    record(:calendar_source_verified, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :microsoft,
      issuer: "tenant-1",
      resource_id: "calendar-1"
    })

    expect(:calendar_source_verified, %{
      connected_account_id: "account-1",
      resource_id: "calendar-1"
    })
  end

  scenario "an account is not connected over IMAP, SMTP and CalDAV" do
    command(:connect_account, %{
      provider: :imap_smtp_caldav,
      handle: "tim@apple.dev",
      owner_id: "member-tim"
    })

    rejected(:supported_provider)
  end

  scenario "the owner shares only the subjects of their emails",
    actor: :member,
    as: "member-tim" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})

    command(:configure_mail, %{
      visibility: :subject,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    expect(:mail_settings_changed, %{visibility: :subject})
  end

  scenario "another member does not change someone's account", actor: :member, as: "member-ana" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})

    command(:configure_mail, %{
      visibility: :share_everything,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    rejected(:only_its_owner)
  end

  scenario "the owner keeps their meetings to themselves", actor: :member, as: "member-tim" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})

    command(:configure_calendar, %{
      visibility: :metadata,
      contact_policy: :none,
      exclude_private_events: true
    })

    expect(:calendar_settings_changed, %{visibility: :metadata, contact_policy: :none})
  end

  scenario "the owner disconnects their account", actor: :member, as: "member-tim" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})
    command(:disconnect_account)
    expect(:disconnected)
  end

  scenario "a disconnected account is not changed", actor: :member, as: "member-tim" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})
    given(:disconnected)
    command(:disconnect_account)
    rejected(:only_a_connected_account)
  end

  scenario "disconnect freezes mail settings", actor: :member, as: "member-tim" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})

    given(:disconnected)

    command(:configure_mail, %{
      visibility: :subject,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    rejected(:only_a_connected_account)
  end

  scenario "disconnect freezes calendar settings", actor: :member, as: "member-tim" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})

    given(:disconnected)

    command(:configure_calendar, %{
      visibility: :metadata,
      contact_policy: :none,
      exclude_private_events: true
    })

    rejected(:only_a_connected_account)
  end

  scenario "another member cannot disconnect an account", actor: :member, as: "member-ana" do
    given(:connected, %{owner_id: "member-tim", provider: :google, handle: "tim@apple.dev"})
    command(:disconnect_account)
    rejected(:only_its_owner)
  end

  scenario "a member blocks a domain" do
    command(:block_handle, %{
      handle: "@spam.example",
      owner_id: "member-tim",
      already_blocked: false
    })

    expect(:handle_blocked, %{owner_id: "member-tim", handle: "@spam.example"})
  end

  scenario "a member does not block a handle twice" do
    command(:block_handle, %{
      handle: "@spam.example",
      owner_id: "member-tim",
      already_blocked: true
    })

    rejected(:blocked_once)
  end

  scenario "the member who blocked a handle unblocks it", actor: :member, as: "member-tim" do
    given(:handle_blocked, %{owner_id: "member-tim", handle: "@spam.example"})
    command(:unblock_handle)
    expect(:handle_unblocked)
  end

  scenario "another member does not unblock it", actor: :member, as: "member-ana" do
    given(:handle_blocked, %{owner_id: "member-tim", handle: "@spam.example"})
    command(:unblock_handle)
    rejected(:only_its_blocker)
  end

  scenario "a handle is unblocked once", actor: :member, as: "member-tim" do
    given(:handle_blocked, %{owner_id: "member-tim", handle: "@spam.example"})
    given(:handle_unblocked)
    command(:unblock_handle)
    rejected(:only_a_blocked_handle)
  end

  scenario "a member's accounts, with Twenty's settings until they change them" do
    given(:connected, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :google,
      handle: "tim@apple.dev"
    })

    query(:connected_accounts_of_member, %{owner_id: "member-tim"})

    answers([
      %{
        handle: "tim@apple.dev",
        mail_visibility: :share_everything,
        mail_contact_policy: :sent,
        calendar_visibility: :share_everything
      }
    ])
  end

  scenario "initial sharing can show email subjects and only meeting metadata" do
    given(:connected, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :google,
      handle: "tim@apple.dev"
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :subject,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given(:calendar_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :as_participant_and_organizer,
      exclude_private_events: false
    })

    query(:connected_accounts_of_member, %{owner_id: "member-tim"})

    answers([
      %{
        connected_account_id: "account-1",
        mail_visibility: :subject,
        calendar_visibility: :metadata,
        mail_contact_policy: :sent,
        calendar_contact_policy: :as_participant_and_organizer
      }
    ])
  end

  scenario "mail and calendar settings change independently" do
    given(:connected, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :google,
      handle: "tim@apple.dev"
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :subject,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given(:calendar_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :none,
      exclude_private_events: true
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    query(:connected_accounts_of_member, %{owner_id: "member-tim"})

    answers([
      %{
        connected_account_id: "account-1",
        mail_visibility: :metadata,
        calendar_visibility: :metadata,
        calendar_contact_policy: :none
      }
    ])
  end

  scenario "a disconnected account leaves the active list" do
    given(:connected, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :google,
      handle: "tim@apple.dev"
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :subject,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given(:calendar_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :none,
      exclude_private_events: true
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given(:disconnected, %{connected_account_id: "account-1"})
    query(:connected_accounts_of_member, %{owner_id: "member-tim"})
    answers([])
  end

  scenario "connecting the same address again starts with its own defaults" do
    given(:connected, %{
      connected_account_id: "account-1",
      owner_id: "member-tim",
      provider: :google,
      handle: "tim@apple.dev"
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :subject,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given(:calendar_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :none,
      exclude_private_events: true
    })

    given(:mail_settings_changed, %{
      connected_account_id: "account-1",
      visibility: :metadata,
      contact_policy: :sent,
      exclude_non_professional_emails: true,
      exclude_group_emails: true
    })

    given(:disconnected, %{connected_account_id: "account-1"})

    given(:connected, %{
      connected_account_id: "account-2",
      owner_id: "member-tim",
      provider: :google,
      handle: "tim@apple.dev"
    })

    query(:connected_accounts_of_member, %{owner_id: "member-tim"})

    answers([
      %{
        connected_account_id: "account-2",
        mail_visibility: :share_everything,
        calendar_visibility: :share_everything,
        calendar_contact_policy: :as_participant_and_organizer
      }
    ])
  end

  scenario "a member's blocklist, without what they unblocked" do
    given(:handle_blocked, %{
      blocklist_entry_id: "entry-1",
      owner_id: "member-tim",
      handle: "@spam.example"
    })

    given(:handle_blocked, %{
      blocklist_entry_id: "entry-2",
      owner_id: "member-tim",
      handle: "bob@example.com"
    })

    given(:handle_unblocked, %{blocklist_entry_id: "entry-2"})
    query(:blocklist_of_member, %{owner_id: "member-tim"})
    answers([%{handle: "@spam.example"}])
  end
end

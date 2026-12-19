defmodule Crm.Domain do
  @moduledoc """
  The words this application's contracts share: its contexts, the glossary of each, and who acts
  in them. A word a contract names a thing with (an aggregate, a field) is a `term` of its
  context's glossary; `mix ehos_contract.check` lists, as a notice, each word no term covers.

  Its `name` is the application's name in EHOS, so its capabilities are `crm.<command>`
  and its roles `crm.<actor>`. The vocabulary is in `deps/ehos_contract/packages/ehos_contract/docs/contract.md`.

  The model follows Twenty's standard objects (twentyhq/twenty): its composite field types are
  the values below, its select fields the enums, and its workspace members the people EHOS
  signs in, whom the CRM points at and never owns.

  A custom value is one closed JSON object with exactly type and value. Match the definition
  and its limits without coercion, duplicate keys, unknown members or nulls at any depth.
  For text require a nonblank string up to 100,000 characters, for number an exact decimal
  JSON number, for boolean true or false, for date a canonical ISO date string and for
  single_choice a stable option ID string. For money accept only an object with integer
  amount_micros and matching currency_code, without rounding. Before entry warn against
  secrets, private correspondence and personal details about others.

  Seal the whole envelope in events and both projections with the owning record's key.
  A person's key covers only that person's own record. Companies and opportunities have
  separate custom value keys. Trash hides both reads. Restore retains value revisions.
  Advance lifecycle revision from zero on every trash and restore. Fail affected reads and
  writes if data is unreadable. On destruction immediately drop both projections and queue
  key erasure. Forget erased rows. Replay in order without backfill or recreating erased
  keys. Reconcile erasure jobs and backups before reopening.

  No implicit access for owners, administrators or automation. Shared directory columns
  also require current directory, relationship and shared view grants. Keep private
  preferences isolated. No filtering, sorting, grouping, dashboard, timeline, workflow,
  import or AI exposure. Only the company and opportunity metric explanations may
  use custom values in active same-record formulas. Require direct unrestricted
  human grants for the query, record, metric, surface and every input in every
  branch, including value history for replay. Settings uses synthetic cases only.

  For all three explanations verify current access, lifecycle and erasure on
  every read. Reject repeated, unknown or mismatched parameters. Do not infer
  a contract start date for annual parameters. A protected reference binds the original user and scope to one
  UTC cut for twelve months from issue. Retain old keys for reading until
  expiry unless revoked. Reconstruct the exact versions locally or refuse.
  Never store results, log references or put them in view URLs or definitions.
  Return no evidence on denial. Only known results include a final value.
  """

  use EhosContract.Domain, name: :crm, language: :en

  subdomain(:relationships, "Customer relationships", type: :core)
  subdomain(:sales, "Sales", type: :core)
  subdomain(:collaboration, "Collaboration", type: :supporting)
  subdomain(:communication, "Communication", type: :supporting)
  subdomain(:marketing, "Marketing", type: :supporting)

  context :directory, "Companies and people", subdomain: :relationships do
    term("Company", definition: "An organisation the business has or wants a relationship with")
    term("Person", definition: "Someone the business knows, who may work at a company")
    term("Domain", definition: "A company's web domain, which no other company has")

    term("Account owner",
      definition: "The workspace member who answers for the relationship with a company"
    )

    term("Workspace member", definition: "A person of the business who works in the CRM")

    term("Details",
      definition: "What describes a record, as it is now: a name, links, ways to reach"
    )

    term("Trash", definition: "Where a deleted record waits, and from where it is restored")
    term("Email", definition: "A person's email address; the primary one is no other person's")
  end

  context :pipeline, "Opportunities", subdomain: :sales do
    term("Opportunity", definition: "A deal the business may win with a company")
    term("Stage", definition: "How far an opportunity has gone, from new to customer")
    term("Point of contact", definition: "The person the business deals with on an opportunity")
    term("Owner", definition: "The workspace member who works an opportunity")
    term("Amount", definition: "What an opportunity is worth, in a currency")
    term("Close date", definition: "When an opportunity is expected to close")
  end

  context :activities, "Notes, tasks and timeline", subdomain: :collaboration do
    term("Note", definition: "Text a member writes down, linked to the records it is about")
    term("Task", definition: "Something a member has to do, with a status and a due date")
    term("Assignee", definition: "The workspace member a task is given to")
    term("Body", definition: "The text of a note or a task")

    term("Record",
      definition: "A company, a person or an opportunity, which notes and tasks link to"
    )

    term("Timeline", definition: "What happened to a record, newest first, and who did it")
    term("Activity", definition: "One line of a record's timeline")
    term("Company", definition: "A company of the directory, as a record something links to")
    term("Person", definition: "A person of the directory, as a record something links to")

    term("Opportunity",
      definition: "An opportunity of the pipeline, as a record something links to"
    )

    term("Attachment",
      definition: "A file a member attached to a record, a note, a task or a meeting"
    )

    term("File", definition: "The bytes of an attachment, stored by the CRM, at most 25 MB")
    term("Category", definition: "What kind of file an attachment is: an image, a document…")

    term("Meeting",
      definition: "A meeting of a connected calendar, as a record something links to"
    )

    term("Dashboard",
      definition: "A page of widgets members build to watch the CRM's records, shared by all"
    )

    term("Widget",
      definition:
        "A chart over one of the CRM's lists: a number, bars, or a table, grouped by a field"
    )

    term("Layout", definition: "The widgets of a dashboard, in the order they are shown")
  end

  context :communication, "Email and calendar", subdomain: :communication do
    term("Connected account",
      definition: "A member's mailbox and calendar at a provider, which the CRM imports from"
    )

    term("Handle", definition: "An email address, as an account or a participant uses it")
    term("Visibility", definition: "How much of an imported email or meeting other members see")
    term("Blocklist", definition: "The addresses and domains a member never imports from")
    term("Email", definition: "A message imported from a connected account")

    term("Thread",
      definition: "The emails of one conversation, linked to the records it is about"
    )

    term("Participant", definition: "Someone an email or a meeting names, by their handle")
    term("Correspondent", definition: "Whoever a handle belongs to, known to the CRM or not")
    term("Meeting", definition: "A calendar event imported from a connected account")

    term("Owner",
      definition: "The workspace member who connected an account, or blocked a handle"
    )

    term("Company", definition: "A company of the directory, as a record something links to")
    term("Person", definition: "A person of the directory, as a record something links to")

    term("Opportunity",
      definition: "An opportunity of the pipeline, as a record something links to"
    )
  end

  context :campaigns, "Email campaigns", subdomain: :marketing do
    term("Campaign",
      definition: "An email sent to the people of a list, written once, sent at a time"
    )

    term("List", definition: "People a campaign is sent to, each on it once")
    term("Member", definition: "A person on a list")

    term("Delivery",
      definition: "One person's message of a campaign: queued, sent, failed, skipped"
    )

    term("Suppression",
      definition: "A person who unsubscribed, to whom no campaign is sent until they come back"
    )

    term("Recipient", definition: "The person a delivery is for, as the links in it say")
    term("Person", definition: "A person of the directory, as a list's member")
    term("Body", definition: "The text of a campaign's message, in markdown")
  end

  context :automation, "Workflows", subdomain: :collaboration do
    term("Workflow", definition: "Steps the CRM runs by itself when its trigger fires")

    term("Version",
      definition: "A workflow's trigger and steps as written once: a draft, active, or put aside"
    )

    term("Trigger",
      definition: "What starts a run: a record's event, a member, a schedule, or a call"
    )

    term("Step", definition: "One thing a run does: a command, a query, a test, a wait, an email")
    term("Run", definition: "One time a workflow's active version went through its steps")
    term("Record", definition: "The company, person, opportunity, note or task a run is for")
  end

  relation(:customer_supplier, upstream: :directory, downstream: :campaigns)
  relation(:anticorruption_layer, upstream: :mail_relay, downstream: :campaigns)
  relation(:customer_supplier, upstream: :directory, downstream: :pipeline)
  relation(:customer_supplier, upstream: :directory, downstream: :activities)
  relation(:customer_supplier, upstream: :pipeline, downstream: :activities)
  relation(:customer_supplier, upstream: :directory, downstream: :communication)
  relation(:customer_supplier, upstream: :pipeline, downstream: :communication)
  relation(:customer_supplier, upstream: :communication, downstream: :activities)
  relation(:anticorruption_layer, upstream: :mailbox, downstream: :communication)
  relation(:anticorruption_layer, upstream: :calendar_provider, downstream: :communication)

  relation(:anticorruption_layer, upstream: :ecb_feed, downstream: :directory)
  relation(:anticorruption_layer, upstream: :formula_drafting, downstream: :directory)

  actor(:industry_administrator, :human, "Industry administrator", context: :directory)
  actor(:reporting_admin, :human, "Organization reporting administrator", context: :directory)

  actor(:ecb_sync, :system, "ECB reference rate import",
    backed_by: :ecb_feed,
    context: :directory
  )

  actor(:member, :human, "Workspace member")
  actor(:field_admin, :human, "Custom field administrator")
  actor(:metric_admin, :human, "Organization metric administrator")
  # The imports record in communication, and create the people and companies they meet in the
  # directory (Twenty's contact auto-creation), so neither is bound to one context.
  actor(:mail_sync, :system, "Mailbox import", backed_by: :mailbox)
  actor(:calendar_sync, :system, "Calendar import", backed_by: :calendar_provider)

  actor(:mailer, :system, "Campaign sender", backed_by: :mail_relay, context: :campaigns)

  actor(:recipient, :system, "A campaign's recipient, through the links in its message",
    context: :campaigns
  )

  # A workflow's steps are dispatched as the workflow itself, not as the member who activated it:
  # EHOS gives no lasting credential for a person (docs/data-model.md, "Decisions").
  actor(:workflow, :system, "Workflow runner")

  subject(:person, "Person")
  subject(:company_account_context, "Company account context")
  subject(:company_custom_values, "Company custom values")
  subject(:opportunity_custom_values, "Opportunity custom values")
  subject(:booking_evidence, "Booking revision evidence")
  subject(:workspace_member, "Workspace member")
  subject(:correspondent, "Correspondent")

  entity(:workspace_member, "Workspace member",
    context: :directory,
    identity: :workspace_member_id
  )

  external(:ecb_feed, "ECB daily reference rates",
    direction: :inbound,
    unavailable_looks_like:
      "Refresh fails. The last valid dated table remains in use with a warning when overdue"
  )

  external(:formula_drafting, "Metric formula drafting service",
    direction: :bidirectional,
    unavailable_looks_like:
      "Formula suggestions are unavailable. Manual editing and active calculations continue"
  )

  external(:mailbox, "Mailbox provider (Google, Microsoft)",
    direction: :inbound,
    unavailable_looks_like: "New emails stop appearing on records"
  )

  external(:calendar_provider, "Calendar provider (Google, Microsoft)",
    direction: :inbound,
    unavailable_looks_like: "New and changed meetings stop appearing on records"
  )

  external :mail_relay, "EHOS's mail API, over the company's relay",
    direction: :bidirectional,
    unavailable_looks_like: "A campaign's deliveries stay queued, and none is sent" do
    operation(:send_message, "Send one recipient a campaign's message")
  end

  value :industry_node, label: "Industry in the directory tree" do
    field(:industry_id, :id)
    field(:name, :string)
    field(:parent_id, :id, optional: true)
    field(:archived, :boolean)
  end

  # Twenty's composite field types.

  value :full_name, label: "Name" do
    field(:first_name, :string, optional: true)
    field(:last_name, :string, optional: true)
  end

  value :emails, label: "Emails" do
    field(:primary_email, :string, optional: true)
    field(:additional_emails, {:list, :string}, optional: true)
  end

  value :phone, label: "Phone" do
    field(:number, :string)
    field(:country_code, :string, optional: true)
    field(:calling_code, :string, optional: true)
  end

  value :phones, label: "Phones" do
    field(:primary_phone_number, :string, optional: true)
    field(:primary_phone_country_code, :string, optional: true)
    field(:primary_phone_calling_code, :string, optional: true)
    field(:additional_phones, {:list, :phone}, optional: true)
  end

  value :link, label: "Link" do
    field(:url, :string)
    field(:label, :string, optional: true)
  end

  value :links, label: "Links" do
    field(:primary_link_url, :string, optional: true)
    field(:primary_link_label, :string, optional: true)
    field(:secondary_links, {:list, :link}, optional: true)
  end

  value :address, label: "Address" do
    field(:street1, :string, optional: true)
    field(:street2, :string, optional: true)
    field(:city, :string, optional: true)
    field(:postcode, :string, optional: true)
    field(:state, :string, optional: true)
    field(:country, :string, optional: true)
    field(:latitude, :decimal, optional: true)
    field(:longitude, :decimal, optional: true)
  end

  value :currency_code, :string, label: "Currency" do
    invariant(:iso_4217, "A currency is named by its three-letter ISO 4217 code",
      violated_by: ["usd", "US", "EURO", ""],
      satisfied_by: ["USD", "EUR", "PLN"]
    )
  end

  value :money, label: "Amount" do
    field(:amount_micros, :integer, label: "Amount, in millionths of the currency")
    field(:currency_code, :currency_code)
  end

  value :rich_text, label: "Rich text" do
    field(:markdown, :string, optional: true)
    field(:tiptap, :string, optional: true, label: "The editor's document, as JSON")
  end

  value :handle, :string, label: "Address or domain" do
    invariant(:email_or_domain, "A handle is an email address, or a domain written @domain",
      violated_by: ["anna", "anna@", "@", "example.com"],
      satisfied_by: ["anna@example.com", "@example.com"]
    )
  end

  # Twenty's select fields.

  value(
    :opportunity_stage,
    {:enum,
     [
       new: "New",
       screening: "Screening",
       meeting: "Meeting",
       proposal: "Proposal",
       customer: "Customer"
     ]},
    label: "Stage"
  )

  value(
    :file_category,
    {:enum,
     [
       archive: "Archive",
       audio: "Audio",
       image: "Image",
       presentation: "Presentation",
       spreadsheet: "Spreadsheet",
       text_document: "Text document",
       video: "Video",
       other: "Other"
     ]},
    label: "Category"
  )

  value(
    :custom_record_kind,
    {:enum, [company: "Company", person: "Person", opportunity: "Opportunity"]},
    label: "Custom record kind"
  )

  value(
    :custom_field_type,
    {:enum,
     [
       text: "Text",
       number: "Number",
       money: "Money",
       boolean: "Boolean",
       date: "Date",
       single_choice: "Single choice"
     ]},
    label: "Custom field type"
  )

  value(:custom_field_status, {:enum, [active: "Active", archived: "Archived"]},
    label: "Custom field status"
  )

  value(:field_dependency_status, {:enum, [blocked: "Blocked", clear: "Clear"]},
    label: "Field dependency status"
  )

  value(:metric_record_kind, {:enum, [company: "Company", opportunity: "Opportunity"]},
    label: "Metric record kind"
  )

  value(:metric_output, {:enum, [money: "Money", number: "Number", percent: "Percent"]},
    label: "Metric output"
  )

  value(:metric_mode, {:enum, [manual: "Manual", formula: "Formula"]}, label: "Metric mode")

  value(
    :metric_reference,
    {:enum, [clear: "Clear", referenced: "Shared table reference", unverifiable: "Unverifiable"]},
    label: "Shared Companies reference check"
  )

  value(:metric_dependency_status, {:enum, [blocked: "Blocked", clear: "Clear"]},
    label: "Metric dependency status"
  )

  value :metric_definition, label: "Immutable business definition" do
    field(:key, :string)
    field(:name, :string)
    field(:abbreviation, :string)
    field(:meaning, :string)
    field(:record_kind, :metric_record_kind)
    field(:output_type, :metric_output)
    field(:aggregation, :string)
    field(:surfaces, {:list, :string})
    field(:mode, :metric_mode)
    field(:read_scope, :string)
  end

  value(:workspace_view_kind, {:enum, [company: "Companies", person: "People"]},
    label: "Directory of a workspace view"
  )

  value(:widget_kind, {:enum, [number: "Number", bar: "Bars", table: "Table"]},
    label: "Kind of widget"
  )

  value :widget, label: "Widget" do
    field(:title, :string)
    field(:kind, :widget_kind)
    field(:query, :string, label: "The list it reads, as its query's capability: crm.<query>")
    field(:parameters, :string, optional: true, label: "The query's parameters, as JSON")
    field(:group_by, :string, optional: true, label: "The field the rows are grouped by")
    field(:width, :integer, optional: true, label: "Its width, in quarters of the page")
  end

  value :layout, label: "Layout" do
    field(:widgets, {:list, :widget})
  end

  value(
    :campaign_status,
    {:enum,
     [
       draft: "Draft",
       scheduled: "Scheduled",
       sending: "Sending",
       sent: "Sent",
       sent_with_errors: "Sent with errors",
       cancelled: "Cancelled"
     ]},
    label: "Status of a campaign"
  )

  value(
    :delivery_state,
    {:enum,
     [queued: "Queued", sending: "Sending", sent: "Sent", failed: "Failed", skipped: "Skipped"]},
    label: "State of a delivery"
  )

  value(
    :skip_reason,
    {:enum,
     [
       unsubscribed: "Unsubscribed",
       no_email: "No email",
       person_gone: "No longer in the directory",
       cancelled: "Campaign cancelled"
     ]},
    label: "Why a delivery was skipped"
  )

  value(
    :trigger_kind,
    {:enum,
     [
       record_event: "A record's event",
       manual: "By hand",
       cron: "On a schedule",
       webhook: "A call"
     ]},
    label: "Kind of trigger"
  )

  value :workflow_trigger, label: "Trigger" do
    field(:kind, :trigger_kind)
    field(:event, :string, optional: true, label: "The timeline's event, as company.added")
    field(:cron, :string, optional: true, label: "When, as a crontab line, in UTC")
  end

  value(
    :step_kind,
    {:enum,
     [
       create_record: "Create a record",
       update_record: "Update a record",
       delete_record: "Delete a record",
       find_records: "Find records",
       if_else: "If",
       iterator: "For each",
       delay: "Wait a while",
       wait_for_event: "Wait for an event",
       send_email: "Send an email"
     ]},
    label: "Kind of step"
  )

  value :workflow_step, label: "Step" do
    field(:kind, :step_kind)

    field(:capability, :string,
      optional: true,
      label: "The command or query it calls, crm.<name>"
    )

    field(:input, :string, optional: true, label: "Its input, as JSON with {{…}} placeholders")
    field(:condition, :string, optional: true, label: "A test, as {{steps.0.count}} > 0")
    field(:skip, :integer, optional: true, label: "How many steps a failed test skips")
    field(:minutes, :integer, optional: true, label: "How long it waits")

    field(:event, :string,
      optional: true,
      label: "The event it waits for, as task.status_changed"
    )

    field(:to, :string,
      optional: true,
      label: "Who an email goes to, an address or a placeholder"
    )

    field(:subject, :string, optional: true)
    field(:text, :string, optional: true)
  end

  value(
    :run_status,
    {:enum, [running: "Running", completed: "Completed", failed: "Failed"]},
    label: "Status of a run"
  )

  value(:task_status, {:enum, [todo: "To do", in_progress: "In progress", done: "Done"]},
    label: "Status"
  )

  value :task_page_item, label: "Readable task in the list or board" do
    field(:task_id, :id)
    field(:title, :string, optional: true)
    field(:status, :task_status)
    field(:assignee_id, {:id, :workspace_member}, optional: true)
    field(:due_at, :timestamp, optional: true)
    field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)
    field(:due_group, {:enum, [:overdue, :today, :next_seven_days, :later, :undated, :done]})
  end

  value :restricted_task_page_item, label: "Restricted task" do
    field(:due_at, :timestamp, optional: true)
    field(:due_kind, {:enum, [:calendar_day, :instant]}, optional: true)

    field(:owner_name, :string,
      optional: true,
      label: "Contact owner display name only when independently authorized, never inferred"
    )
  end

  value(
    :provider,
    {:enum, [google: "Google", microsoft: "Microsoft", imap_smtp_caldav: "IMAP, SMTP, CalDAV"]},
    label: "Provider"
  )

  value(
    :mail_visibility,
    {:enum, [metadata: "Metadata", subject: "Subject", share_everything: "Everything"]},
    label: "What others see of an email"
  )

  value(:calendar_visibility, {:enum, [metadata: "Metadata", share_everything: "Everything"]},
    label: "What others see of a meeting"
  )

  value(
    :mail_contact_policy,
    {:enum, [sent_and_received: "Sent and received", sent: "Sent", none: "Never"]},
    label: "Whose emails create people"
  )

  value(
    :calendar_contact_policy,
    {:enum,
     [
       as_participant_and_organizer: "As participant and organizer",
       as_participant: "As participant",
       as_organizer: "As organizer",
       none: "Never"
     ]},
    label: "Whose meetings create people"
  )

  value(:message_direction, {:enum, [incoming: "Incoming", outgoing: "Outgoing"]},
    label: "Direction"
  )

  value(
    :exchange_provenance,
    {:enum,
     [
       unknown: "No verified exchange time",
       gmail_internal_date: "Gmail accepted incoming mail",
       outlook_received_date_time: "Outlook received incoming mail",
       outlook_sent_date_time: "Outlook sent outgoing mail"
     ]},
    label: "Source of the verified exchange time"
  )

  value(
    :participant_role,
    {:enum, [from: "From", to: "To", cc: "Cc", bcc: "Bcc", reply_to: "Reply to"]},
    label: "Role"
  )

  value(
    :response_status,
    {:enum,
     [
       needs_action: "Not answered",
       declined: "Declined",
       tentative: "Maybe",
       accepted: "Accepted"
     ]},
    label: "Answer"
  )

  value :message_participant, label: "Participant of an email" do
    field(:correspondent_id, :id, subject: :correspondent)
    field(:role, :participant_role)
    field(:handle, :string, optional: true, personal: :correspondent_id)
    field(:display_name, :string, optional: true, personal: :correspondent_id)
    field(:person_id, :id, optional: true, label: "The person the handle is matched to")
    field(:workspace_member_id, {:id, :workspace_member}, optional: true)
  end

  value :meeting_participant, label: "Participant of a meeting" do
    field(:correspondent_id, :id, subject: :correspondent)
    field(:handle, :string, optional: true, personal: :correspondent_id)
    field(:display_name, :string, optional: true, personal: :correspondent_id)
    field(:organizer, :boolean)
    field(:response_status, :response_status)
    field(:person_id, :id, optional: true, label: "The person the handle is matched to")
    field(:workspace_member_id, {:id, :workspace_member}, optional: true)
  end
end

# The data model

Crm's model is [Twenty](https://github.com/twentyhq/twenty)'s standard objects, as they stood in
October 2026, written as an EHOS domain and contracts. This page says how Twenty's model was
translated and why; the contracts in `lib/crm/contracts/` are the model itself, and
`mix ehos_contract.view --details` prints it.

## How Twenty's model becomes contracts

| Twenty | Here |
| --- | --- |
| An object whose records people decide about (Company, Person, Opportunity, Note, [Task](phoenix.md#task-deadlines)) | An aggregate, decided by its contract, and a read model that is its table |
| `deletedAt`, the trash | A lifecycle, active ⇄ deleted → destroyed: a deleted record is restored, and is not changed until it is; destroyed, it is gone for good |
| `createdBy`, `updatedBy` | The actor of every event, which the engine keeps |
| `TimelineActivity` | The read model `activities` of `crm.timeline`, written from every contract's events |
| `WorkspaceMember` | EHOS's person, the entity `workspace_member`: the CRM points at it, never keeps it |
| A composite field (FULL_NAME, EMAILS, PHONES, LINKS, ADDRESS, CURRENCY, RICH_TEXT) | A value of the domain (`lib/crm/domain.ex`) |
| A SELECT field (stage, status, visibility…) | An enum value of the domain |
| NoteTarget, TaskTarget, MessageThreadTarget, CalendarEventTarget | A link: the commands `link_*` and `unlink_*`, naming exactly one company, person or opportunity (`Crm.Links`) |
| A unique index (company domain, person primary email, blocklist handle) | An invariant, decided on what the host supplies (`Crm.Supplier`) |
| ConnectedAccount with its MessageChannel and CalendarChannel | The aggregate `connected_account`: who owns it, and its settings, never its tokens |
| Message, MessageParticipant, CalendarEvent, CalendarEventParticipant | Facts the mail and calendar imports record (`recorded_by:`), as Twenty's sync does |
| Attachment, with its file in storage | The aggregate `attachment` of `crm.attachments`, on exactly one record, note, task or meeting; its bytes in the table `attachment_files`, outside the log |
| A call recording or transcript | An attachment on its meeting, of category audio, video or text document |
| Dashboard, with its widgets | The aggregate `dashboard` of `crm.dashboards`: a title and a layout, each widget a chart over one of the CRM's lists |
| Favorite | A row of the table `favorites`, the member's own, with no contract |
| Workflow, WorkflowVersion, WorkflowRun | `crm.workflows`: the aggregates `workflow`, `version` (draft, active, put aside, archived) and `run`, recorded by `:workflow` |
| Email campaign, its list, its recipients' messages | `crm.campaigns`: the aggregates `list`, `campaign`, `delivery` (one per person) and `suppression` (one per person who unsubscribed) |

## Rules worth knowing

- **Uniqueness is decided, not indexed.** Two active companies never share a domain
  (`https://www.Airbnb.com/x` and `airbnb.com` are one, `Crm.Companies.DomainName`), and two active
  people never share a primary email, compared in lower case. The command's decision reads whether
  the value is in use from the host, which reads the read model dispatch writes in the same
  transaction. Two requests at the same moment can still both pass, which Twenty's unique indexes
  would refuse; the tables keep plain indexes, so a rebuild never fails on history.
- **Whose data is whose.** A person's details are sealed with the person's key (`subject_id`, the
  person's own id, in every event of `crm.people`). The handles and names in imported emails and
  meetings are their correspondent's, and what an email or a meeting says is its sender's or
  organizer's. A connected account's handle is its member's. Erasing any of them
  (`EhosContract.erase/3`) leaves the log saying what happened and no longer about whom, and each
  read model blanks what it kept.
- **Only the owner changes an account**, and only the member who blocked a handle unblocks it
  (`actor_is`). Who connects or blocks is the credential's subject, supplied by the host, never sent.
- **Another member sees an email or a meeting as much as its account shares**: everything, the
  email subject, or who and when. Its owner sees all of it. The opening event retains Twenty’s
  defaults (everything shared, people created from sent mail, private meetings imported).
  [Initial sign-in](operations.md#disconnect-and-pending-imports) sets both sharing levels
  before the first sync.
- **Disconnect freezes each channel’s sharing for existing history.** The active list drops
  the connection. The ordered account stream supplies the owner and final settings, including
  the original defaults for an untouched channel. A new connection has an independent history.
  A missing stream, erased owner or unverified setting grants no access, even to the owner.
  Current query grants still apply. The private resolver checks them through the EHOS authorizer,
  which records an authorization decision. It never grants synchronization rights.
- **An email or a meeting is a record's** when it names one of the record's people (the person, or
  a company's people), or when a member linked its thread or it to the record by hand.
  A thread link requires both thread and mail access and at least one visible email.
  Only visible items count. Meeting metadata omits the title, description, location,
  conference service and link. Cancellation excludes the meeting even after another change.
- **The member timeline follows current record visibility.** An imported email or meeting
  appears only if the corresponding record query still includes it. Thread links require
  a visible thread on the record. Meeting links require a visible meeting there. Filtering
  precedes counts and rendering. Workflow triggers and waits use the complete activity log.
- **An import belongs to one connection.** The original system import must occur after it
  opens and before it closes. The queries check typed event streams in batches using their
  required identity tags. Missing or conflicting imports give no access. Matching provider
  identifiers on another connection neither authorize nor suppress a separate copy.
  A legacy change after closure cannot replace the last valid meeting. For an indexed
  candidate, the query recovers its last in-window snapshot with current erasure and links,
  then checks participants and ordering again. Before release, check for late changes that
  removed participants from the index. If found, recover those associations before opening
  reads. A lookup by a missing association alone cannot discover the candidate.

- **Only completed imports establish exchange dates.** The private evidence in
  [the import contract](../lib/crm/contracts/import_evidence.ex) points to exact revisions.
  An attempt observes each source revision once in its recording transaction. The first
  completion binds that channel, connection, owner and verified resource to the count and
  digest of the same ordered observations. It commits with the final cursor. A replacement
  attempt fences the old writer even at the same cursor. An expired cursor starts a fresh
  attempt. Empty runs confirm nothing from previous batches. A repeat can confirm only a
  freshly seen, matching incomplete revision on its own connection. Historical receipts
  without observations stay unverified.
- **Receipt and exchange have different meanings.** The display receipt may use a fallback.
  Normal inbound Gmail uses `internalDate` as acceptance time unless the message carries
  the conflicting `SENT` label. Known header-derived migration dates are unreliable.
  Gmail lets an [importer](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/import)
  choose the date source, but the [message](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages)
  exposes neither that choice nor migration status. CRM cannot distinguish these imports
  from normal delivery, so an imported message can contribute a header-derived date.
  Outgoing Gmail has no verified send time. Outlook uses receipt for
  incoming and send for outgoing. Missing, invalid, contradictory and future evidence
  contributes no date. Meetings contribute their scheduled end after a valid timed interval,
  without implying attendance. All-day, ambiguous and canceled meetings contribute none.
- **Evidence grants no access.** The projection keeps opaque references only. The reader
  checks current directory, channel and applicable thread grants, frozen sharing, erasure
  and typed record links in one snapshot. It uses the greatest completed source position
  per item, then the latest completion. An incomplete change retains the prior end only
  while the association survives. Cancellation takes effect immediately. A completed
  replacement supersedes even if it supplies no date. Sender erasure destroys personal
  exchange fields without breaking other entries in the manifest. Owner erasure removes
  the references. See [recovery](operations.md#recovering-import-evidence).

- **Last contact belongs to the viewer.** [Accounts](../lib/crm/contracts/accounts.ex)
  accepts one kind and 1–100 distinct IDs in order. Repeat `record_ids` in GET.
  A wrong kind, missing, erased, trashed or unauthorized target invalidates the batch.
  The viewer needs unrestricted list and find grants, including for people matched at
  a company, and each channel’s read grant. Only current participants count. Manual
  links alone never qualify. Mail requires the incoming sender or a direct outgoing
  recipient. CRM campaigns supply no evidence. External bulk mail is not always identifiable.
  No reliable exchange means a null time. Apply the same checks before sorting or totals.
- **Freshness covers only the viewer’s authorized active imports.** Account settings
  access is required. A verified sync is current regardless of contact age. Failures,
  incomplete revisions and pending or parked work are stale. Shared or retained history
  alone, missing authority or unverified projection state give no coverage. A delayed
  completion affects only that connection and channel. All rows share one snapshot and instant.

- **The trash empties itself.** A record deleted to the trash is destroyed for good 30 days later
  unless it is restored (`process_manager :empty_trash` in each record contract); deleting it again
  starts the 30 days over. A member with the destroy grant can act immediately, including
  after a second deletion. The API accepts only the record ID. The host supplies no
  expectation for a member and rejects any attempt to send `expected_deletion_id`.
  Only the empty-trash manager issues an automatic command. Its expectation must match
  the current deletion event ID, and the command timestamp must be at least 30 days
  after that event, down to the microsecond. A stale request leaves every claim intact.
  See [timer recovery](operations.md#trash-timer-cutover-and-recovery) before upgrading.
- **Destroyed is gone.** A destroyed record leaves its read model. Its people work at no
  company. An opportunity loses its company or point of contact. Notes and tasks lose
  their links to it. The log keeps that it was destroyed. A destroyed person is
  also erased (`EhosContract.erase/3`), so their details are unreadable in the log too.

- **A meeting file requires full meeting access and the relevant file grant.** The active
  list, trash, lookup and download check the verified target, even when a different kind
  of record has the same ID. An unresolved claim grants nothing. A denied download has
  the same response as a missing file. The record panel narrows the list to its exact
  target and checks current meeting visibility again on navigation, retry and changes.
  A title can be absent even when the member has full access.
- **A file is stored, then claimed.** The page stores the bytes (`Crm.Attachments.FileStore`) and
  `attach_file` claims them by `file_id` in the same transaction; its size and checksum are the
  stored file's, supplied by the host, so a file over 25 MB is refused whoever calls, and a file is
  claimed once. A file an upload left unclaimed is not attached to anything.
- **A parent takes only its proven files with it.** Manual destruction and the trash
  timer remove active and trashed claims only when both the target field and ID match.
  A company can share an ID with a person or meeting without sharing its files. Uncertain
  claims and bytes remain for reconciliation. They delay neither destruction nor person
  erasure. Destroying an attachment directly still removes its claim and bytes.

- **A widget shows what its viewer may read.** It names a list (`crm.list_*`), the list's own
  parameters and a field to group by, which `crm.dashboards` holds to the lists' declarations
  (`Crm.Dashboards.Lists`); a personal field groups nothing. Its numbers are counted when the
  dashboard is looked at, by asking the list as the viewer.

- **What an import records is Twenty's choice of what to import.** Google and Microsoft only
  (`connect_account` refuses IMAP, SMTP and CalDAV); drafts never; nothing from a handle on the
  owner's blocklist, `@domain` covering its subdomains; group addresses and mailing lists when the
  account leaves them out, private meetings likewise. An email's or a meeting's id is derived from
  the account and the provider's id, and a correspondent's from the handle in lower case
  (`Crm.Import.Ids`), so a second run records nothing twice. A handle is a person's when it is
  their primary email, or else one of their additional ones, in any case.

- **The imports create the people and companies they meet** (Twenty's contact auto-creation,
  `Crm.Import.Contacts`), before they record, as the account's policy says: the recipients of
  what the owner sent, or everyone in what they sent and received; everyone in the meetings they
  were invited to, organized, or both. Work addresses only, never a member's; a company per work
  domain; a person in the trash restored, anyone else added and named from their display name or
  their address. The imports issue `add_person`, `restore_person`, `move_person_to_company` and
  `add_company` as `mail_sync` and `calendar_sync`, which those commands' `by:` names. A record's
  emails and meetings are still found from their participants when asked, so an email recorded
  before its person existed is found once they do.

- **A campaign goes through EHOS's mail API alone** (`needs.mail`, `external`), from the
  installation's address, once someone holding `ehos.mail.manage` agrees for the environment. The
  sender (`Crm.Campaigns.Sender`, `:mailer`) makes one call per recipient, so that each message's
  open image, links and unsubscribe page are its own: at most 60 a minute and 1000 a day. A
  delivery is queued, sending, sent, failed or skipped; opened and clicked are recorded once per
  delivery by its signed links (`:recipient`), and a person who unsubscribes gets no campaign until
  a member brings them back. A sent or cancelled campaign is never changed again. Delivered,
  bounced and complained are not known: the relay does not say.

- **A workflow runs as itself.** Its steps (`Crm.Workflows.Runner`) dispatch commands and ask
  queries as the system actor `:workflow`, which the `by:` of every command and query a step may
  call names (`Crm.Workflows.Steps` reads them from the contracts). Triggers: a record's event from
  the timeline, by hand, a crontab line in UTC, and a webhook (`POST /hooks/workflows/:id`) with a
  credential holding `crm.trigger_workflow`. Steps: create, update and delete a record, find
  records, if, for each, delay, wait for an event, send an email; a step refused fails the run with
  the rule's name. Only a draft is activated, or the version last active once put aside, and
  activating one puts the previous active version aside.
- **A run is done at most once.** A run starts once, whatever starts it again; a step that
  crashes, or a job cut off, ends the run as crashed or interrupted rather than running its steps
  again, an email sent twice. The event trigger reads the timeline by when its rows were written,
  from where it last read less fifteen minutes, for rows written late; an event more than a day
  before that, a timeline written again, starts nothing. A schedule missed while the trigger did
  not run fires once, at its latest minute due, an hour back at most.

## Directory filters

[Saved opportunity views](phoenix.md#saved-opportunity-views) resolve active deals at read time.
[DirectoryFilters](../lib/crm/directory_filters.ex) compiles an internal filter into a
predicate over authorized, string-keyed fixtures. The caller chooses the record kind
and supplies a trusted catalogue such as `%{company: %{"custom:42" => :boolean}}`.
Include only active fields and choices readable by the current viewer. Use stable IDs
so renames preserve meaning. Recompile for each viewer and after permission or definition
changes. An unavailable field invalidates the entire filter, even in an unused branch.

A leaf such as `{"field":"custom:42","op":"eq","value":false}` stands alone or belongs
to a nonempty `and` or `or` array. The tree allows 64 nodes including groups and five
levels including the root. Field and choice IDs allow 128 UTF-8 bytes. Text operands
allow 256 bytes of nonblank UTF-8. Equality is exact and text containment is literal
and case-insensitive. Only `unknown` omits the value and matches missing or nil data.
False and zero are known.

Ordering applies to ISO calendar dates, numbers, counts, ratings and money. Numeric
magnitude is bounded by the maximum signed 64-bit integer. Counts and money require
nonnegative integers and ratings run from one to five. Money compares `amount_micros`
only within the same explicit `currency_code`. The [fixture tests](../test/crm/directory_filters_test.exs)
cover the grammar independently of public list queries.

## Company pages

[Company pages](../lib/crm/companies/page_companies.ex) decode the existing company
row through the narrower directory read model. An unrestricted member credential
must allow paging, listing and finding companies on every request. These grants cover
the directory fields together. A scope on any of them refuses the request before
record SQL. [Main contact](operations.md#company-main-contact) and [account context](operations.md#company-account-context) leave list, find and workflow reads unchanged.

The filter catalogue uses the stored company and owner IDs, company name, primary
domain URL and customer annual revenue, separate from [organization metrics](phoenix.md#organization-metrics). The URL includes scheme and
path. Domain uniqueness uses the host separately. Owner order uses the ID displayed
by the member component. [Qualification filters](industries.md#company-qualification) require their own sources.
Unavailable fields invalidate the entire filter before record SQL, even under OR.
Negative revenue fails every money comparison and stays distinct from missing revenue.

Search matches literal text in the name alone. PostgreSQL applies trash state,
search and the full filter before paging. Text order follows the same normalization
as people pages. Missing values come last in either direction and company ID breaks
ties ascending. A change to data or grants can change the next page.

The [API tests](../test/crm_web/page_companies_api_test.exs) check the result shape,
permissions, lifecycle and SQL agreement with fixtures. The [HTTP test](../integration/search_trace_test.exs)
checks both directories with percent-encoded inputs at their byte limits. Bandit
allows a 16 KiB HTTP/1 request line. Upstream proxies need room for the encoded URL
and must keep it out of logs. Clients must keep operands out of navigation history.

## People pages

[PagePeople](../lib/crm/people/page_people.ex) returns existing people rows. Each
request needs unrestricted page, list and find grants for people. Company sorting
uses the active company’s current name, ignoring case. Only this sort joins
companies, and the name stays out of the result. Blank names, trashed companies
and unassigned people sort together last. Filters still use the stored company
ID. Company sorting and every company filter, including an unknown
company or a branch of an OR, also require unrestricted company list and find
grants. A missing people grant refuses the request. A missing conditional grant,
invalid filter or invalid range returns an empty page before reading records.
Retry with a renewed credential after access changes. Workflows keep their
existing list and find queries. [Person ownership](operations.md#person-ownership) uses a separate lookup.

[DirectoryPage](../lib/crm/directory_page.ex) checks the decoded parameter byte
limits before parsing filter JSON and rejects duplicate keys. The SQL predicate
and fixture matcher use the same validated tree. The people catalogue permits
exact company IDs and job titles, missing values and literal job containment.
Omit the search term for all matches. A blank term yields no rows. Search checks
display name, primary email and job title independently. PostgreSQL applies trash
state, filters and search before the offset and limit. Sort text uses ICU lowercase
and byte order, with blank names treated as missing. Surname order compares last
then first name. Nulls come last in either direction and person ID always breaks
ties ascending. Traversal is stable while data and permissions stay unchanged.

The [API tests](../test/crm_web/page_people_api_test.exs) check page boundaries,
grant changes, lifecycle and redaction. As with directory search, clients and
proxies must protect URLs and database operators must protect bind values.

## Directory search

A member needs permission to search, list and open records of the requested kind on every
page. [Crm.Authorizer](../lib/crm/authorizer.ex) asks EHOS for each decision up to the first
refusal, including on direct API calls. Someone with only a shared record can still open it.
The current grants apply to a whole kind. A restricted grant for any of the three calls
refuses the search because a name supplies no record ID to authorize. Other kinds are
independent. Changed grants take effect with the credential presented on the next request.

Search returns only kind, ID and label. Missing or expired credentials get 401. A denied
search gets 403 without records, counts or snippets. The label is the only searchable text.
Companies and people use their display names. Erasure clears a person's name and email never
substitutes for it. [Tasks](../lib/crm/contracts/tasks.ex) use the title in the existing
`data` column in every status. [Opportunities](../lib/crm/contracts/opportunities.ex) use
their name in every stage. Neither reads linked records, task bodies or contact details for
search. The label itself may contain sensitive text. Trash and blank labels are excluded.
The four hit models consume no events and store no copies.

[DirectorySearch](../lib/crm/directory_search.ex) bounds and ranks each kind independently.
Omit the page to start at 1. Missing or mistyped parameters follow EHOS validation. Blank or
overlong terms and out-of-range pages return an empty page without reading record rows.
PostgreSQL lowercases both sides using the `und-x-icu` collation, which the database must
provide. Wildcards are literal. This does not normalize Unicode or remove invisible format
characters. A short page ends traversal. Ties are stable while data and grants stay unchanged.
Concurrent edits can move results between pages. SQL bounds the rows decoded, though a
substring search can still scan the table.

Phoenix filters the term and the bound search query disables Ecto logging. For the four
search queries the endpoint keeps the parsed scalar parameters and clears the raw query
string, including on paths with extra segments. The [trace regression](../integration/search_trace_test.exs)
runs separately with `mix test integration/search_trace_test.exs` because it replaces the
VM's trace exporter. It requires a server span for each response. Clients, proxies and PostgreSQL
operators must also keep request URLs and bind values out of logs. The
[credentialed API tests](../test/crm_web/directory_search_api_test.exs) exercise the grants,
output, lifecycle, page boundaries and log filtering. The four `reaction-without-scenario`
warnings remain visible because the engine's scenario runner supplies no credential.

### Grouped results for the command palette

Keep [RecordSearch](../lib/crm_web/record_search.ex) on the server. Assign `new(term, page)`
as soon as input changes, then call `load(session, pending)` with the signed-in session map.
For asynchronous loads pass the reply through `accept(session, current, reply)` before
rendering. Each request has a fresh reference, even if the term repeats. Drop the state on
close. Render only `{:ok, hits}` in ready groups. Hide `:denied`, distinguish `:empty` from
`:unavailable` and offer `retry(session, current, kind)` for a failed group.

A retry reads only that group unless the verified actor or grants changed, in which case
the context refreshes all groups. Failed renewal clears all hits and returns `:unavailable`.
Sign-out, expiry or a different member clears the search and returns `:expired`. A valid
credential may still carry earlier grants until EHOS renews it.

Pass the selected `{kind, id}` to `open(session, current, selection)`. Use the returned state
even on failure and navigate only for `{:ok, path}`. The selection must belong to both the
displayed page and the freshly authorized page. A changed page can make it `:stale`.
The [group tests](../test/crm_web/record_search_test.exs) cover identical IDs, stale replies,
grant changes, independent recovery and session loss.

## What is not here yet

- **Workflow steps that run code, call any URL or ask an AI**, and a drag-and-drop canvas: the
  steps are an ordered list in a form.

## Decisions

- **Redact the query on every Bandit span at the CRM endpoint.** Bandit records the URL
  before routing. Matching only recognized search paths would expose terms on malformed
  or miscapitalized requests. Redacting the trace leaves the request intact for other
  routes, including queries that read repeated values from the original string.
- **One aggregate per Twenty object, with commands per business act, not one `update`.** Details
  are replaced whole (`edit_*`); an owner, a stage, a status and a link are acts of their own,
  because each is a fact a reader of the timeline asks about. Rejected: Twenty's generic partial
  update, which would make every change one event saying nothing.
- **A link is a command on the note, task, thread or meeting, not a unit of its own.** Twenty's
  target rows exist to join tables; the rule that a record is linked once belongs to the thing
  linked. Rejected: a target aggregate per link, which no rule needs.
- **A read model keeps its row in the log's form, in `data`, with the columns its queries need
  beside it** (`Crm.ReadModels`). A query answers exactly what the contract declares, and a table
  changes only when a query does. Rejected: a column per field, which would duplicate every
  value type in SQL.
- **Verified links are cleared in the transaction that destroys the record**. The read models
  of opportunities, notes, tasks and attachments (with their files) take another context's
  `destroyed` delivered `:in_transaction`, which `mix ehos_contract.check` warns of
  (`in-transaction-across-contexts`), on purpose, so that no page ever shows a link to a record
  that is gone. Rejected: delivering them `:at_least_once`, which would make every page read its
  own writes late for the sake of a rare event.
- **A file's bytes live in an application table, not a bucket**, 25 MB at most, and are read through
  the application, so every download is asked as the person (`crm.find_attachment`). Rejected: a
  bucket over egress, a new outside system and its keys, and presigned links around EHOS's
  authorization. A recording bot is rejected too: a recording is an attachment on its meeting.
- **An attachment keeps its target field privately.** Record IDs can coincide across kinds.
  Only the initial projection writes `attachments.target_kind`. A duplicate leaves the current
  claim alone. Old writers omit the nullable field. For a NULL kind, `AttachmentsTable.target/1`
  checks the exact PostgreSQL stream against the current row, including trash. The store's
  stream API has no limit, so the lookup reads at most 257 events through the engine schema
  and refuses histories longer than 256. Missing or ambiguous evidence cannot establish a
  target. The field proves neither parent existence nor access.
  Under the append lock, each parent destruction checks at most 32 legacy claims for that
  record ID in attachment ID order. This bounds history reads independently of typed
  cleanup. Unchecked claims stay intact even if a separate lookup could resolve them.
  Inferring a kind from surviving parents can misclassify a file. Rebuilding the projection
  can delete bytes. Recovery does neither and leaves old rows untouched. Keep the column on
  rollback. Before using this evidence for access or deletion, reconcile all claims and files
  with zero unexplained mismatches and keep incompatible readers and destructive writers,
  including timers, offline during cutover or rollback.
- **Favorites and [private views](phoenix.md#private-directory-views) are member preferences.**
  Recording either in a contract would turn a private choice into a business fact.
  Dashboards and [workspace views](operations.md#workspace-directory-definitions)
  use contracts so members can trace changes. A plain table would lose that history.
- **The imports' own code creates contacts, not a policy of `crm.people`**: who to create depends
  on the account's settings and on who exists, a lookup no policy may make. Rejected as well: a
  queue of suggested contacts, which is not Twenty's behaviour and which nobody would clear.
- **One call per recipient, not batches of 50**: a message shared by 50 people cannot carry each
  one's links. Rejected: an external sending provider, a new vendor and mail around EHOS's
  agreement and record, and a provider seam with states nothing reports.
- **A workflow's steps act as `:workflow`, not as the member who activated it**: EHOS gives no
  lasting credential for a person. Rejected: no user workflows, and steps outside any boundary
  (code, any HTTP, AI), since egress names fixed hosts.
- **The trash is emptied by a process manager per record contract, not by a daily job**, so the
  rule is the contract's, in its report. Rejected: a job outside the contracts, and destroying by
  hand only, which would keep personal data in the trash for ever.
  The aggregate checks the manager's deletion ID again because its stream can include a
  restore and another deletion that the manager has yet to process. Two deletions can
  share a timestamp or correlation ID. Even a stale request can arrive after both
  deadlines. The event ID distinguishes these periods without changing stored events.
- **The timeline is one contract that consumes the others**, delivered after their commit.
  Rejected: a timeline read model per contract, which could not show a note on the company it is
  linked to.

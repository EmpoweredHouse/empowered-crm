# Operating the CRM

What deploying and running this application takes beyond the cycle in
[DEVELOPMENT.md](../DEVELOPMENT.md), which the template rewrites on an upgrade.

- For local sign-in and credential renewal, see [Local development](local-development.md#sign-in).
- **Secrets per environment**, beside `vault_master_key`: `google_client_id`,
  `google_client_secret`, `microsoft_client_id`, `microsoft_client_secret` and
  `provider_token_key` (32 random bytes, base64: `openssl rand -base64 32`). Losing the token key
  leaves every connected account unable to sync until its member connects it again.
- **The OAuth clients** are registered once per environment's host: at Google, a web client with
  the Gmail and Calendar read-only scopes and the redirect
  `https://<web host>/settings/accounts/callback/google`; at Microsoft (Entra), an app for any
  organization's and personal accounts, with `openid`, `email`, `profile`, `Mail.Read`,
  `Calendars.Read`, `User.Read`, `offline_access` and the redirect `…/callback/microsoft`. In development, give them as
  `GOOGLE_CLIENT_ID` and the rest in the environment (`config/dev.exs`); without them, the settings
  page offers no connect button.
- **Campaigns send nothing until someone holding `ehos.mail.manage` agrees**, per environment, at
  `external` (`ehosctl mail agree`, or the console's Installation page); try one on a preview with
  two test addresses before production.
- **The egress hosts** in `ehos.yaml` are part of the application's authority: the deployment that
  first names them needs `ehos.application.register`.

## Disconnect and pending imports

Disconnect removes the credentials and cursors in the same transaction. Each provider
request checks the live connection under the append lock and releases it before network
I/O. A request already handed off may finish. Contact batches, recordings, token rotation
and cursor writes retake the lock and check the connection and credential generation.
Import batches also check their starting cursor. A closed connection cannot write again.
If another import refreshes the same account’s credentials, the interrupted job discards
its stale response and retries after one second from the current cursor. Each retry
checks that the account is still connected.
Earlier committed work stays in [the account’s history](data-model.md).

Choose mail and calendar sharing before signing in to a new account or one without
credentials. The member needs the connect and account list grants and both configuration
grants. A connection created through the API also needs this step. OAuth records both
choices before installing credentials in one transaction. Other channel preferences stay
as configured. A refusal rolls back the whole setup. If only scheduling fails, use
**Sync now** on the saved account.

Use **Sign in again** on an authorized account to rotate credentials without changing
sharing or cursors. The address must match that account alone at that provider for the
member. A different or ambiguous address cannot switch the target or create an account.
Sign-in expires after ten minutes. Restart it after a change to the member’s connections
at that provider or after an upgrade from the previous sign-in flow.

OAuth verifies both resources before installing either credential. Google checks the
verified subject against the signed-in Gmail profile and reads the owned primary calendar.
Microsoft matches the tenant and object from the code exchange to Graph, then reads the
inbox, sent folder and default calendar. The `profile` scope supplies the object claim.
The issuer and resource IDs are sealed for the owner. Sign-in again requires both
bindings to match. A channel without valid proof cannot start sync.

### Rolling out verified connections

Pause imports and drain old workers before migrating. Deploy the new checks on every
node before resuming imports. Existing retry rows start with zero counted attempts.
Confirm the Microsoft client has the scopes above. For personal and organizational
accounts the ID token object and Graph user ID must match exactly. A shared suffix,
an address or a different representation cannot establish identity. If the check
fails, verify the selected account and tenant and restart sign-in. Escalate a
persistent mismatch without collecting tokens or profile data.

Notify members that older connections without proof stop syncing even with working
credentials. **Sign in again** cannot bind an old history. Have the member disconnect,
connect anew and explicitly choose both sharing levels. Confirm each channel syncs.
The old history remains readable under its existing policy. Never infer a binding from an
address or backfill one over historical imports.

A reconnect skips verified repeats before creating contacts or recording anything.
A meeting keeps the last valid version at disconnect even when the provider later changes
or cancels it. New items in the provider's sync window use the new choices regardless of
age or thread. A matching Message-ID or calendar UID under another key suggests a copy
but cannot prove one. Conflicting or missing evidence leaves a possible copy unshared.

### Recovering import evidence

Keep derived reads disabled and drain incompatible import workers before applying the
additive migration. Existing receipts, source streams and cursors stay in place. Deploy
the new workers together. Graph delta links can retain an earlier field selection.
An omitted send time stays unknown. Never infer one from a receipt or edit a delta link.

Use the EHOS subscription for `crm.import_evidence:read_model:import_eligibility`.
In two isolated recovery copies at the same log position with the same erasures, run
`mix ehos_contract.subscriptions --reset crm.import_evidence:read_model:import_eligibility`
and let each ordered consumer catch up. Compare the rows ordered by observation position
and the checkpoints inside the protected environment. Keep only the comparison result.
Apply the same subsequent events and compare again, including a failed batch, an empty
retry, a confirmed retry and erasure. The import tests exercise these boundaries with
synthetic data. Check `mix ehos_contract.subscriptions` for a running, caught-up
consumer before enabling reads. Never skip a failed observation or completion.

On divergence, stop affected reads, drain incompatible workers and preserve the log
and erasure keys. Correct the reader or projector and repeat both rebuilds and the tail
comparison. Resume imports from the last committed cursor. A retry can only confirm
[the revisions it sees](data-model.md). A new connection cannot repair old evidence.

### Unresolved imports

Before advancing the cursor, sync saves an owner-sealed provider lookup key in
`import_retries`, or the starting cursor when the provider omitted the key. It keeps no
message or meeting content there. A refusal to seal leaves the cursor unchanged.
Each run, including **Sync now**, considers up to ten references, least recently
checked first. A fresh delta containing the same key or page counts as a check and
avoids a second lookup. Each attempt is reserved before lookup, so a failed request
or interrupted worker can consume a turn. An authorization failure or throttling stops
the retry pass without charging untried references. An unavailable lookup
keeps the previous cursor and leaves the attempt incomplete. A missing item can remain
deferred without blocking a successful run. Only items actually observed in that run count.

After three checks a remaining reference is parked. It stays sealed and leaves the
automatic queue. An unchanged conflict never restarts the counter. Count parked
references by channel through authorized read-only monitoring, without opening them.

```sql
SELECT kind, count(*) AS parked
FROM import_retries
WHERE attempts >= 3
GROUP BY kind;
```

These counts include page references and can include unreadable rows after erasure.
They cannot tell how many messages or meetings are missing. Disconnect clears active
and parked references. Owner erasure makes the sealed references unreadable.

If access has expired, use **Sign in again** on the same verified account. Run
**Sync now** for fresh changes. Neither action resets parked work. A later normal
sync can resolve a keyed reference through a verified repeat or fresh evidence
that clears the original conflict. A missing Message-ID or calendar UID alone cannot
clear it. An empty or changed page cannot establish what happened to a keyless item,
so its reference remains even if a later page supplies importable records.

Providers may never return an item again. A reference alone cannot reconstruct it.
There is no manual release or force-retry command. For persistent ambiguity escalate
the channel, counts and sync status to the CRM process owner for clarification.
Leave the copy unshared pending an approved recovery path. Never edit counters,
disconnect to force a replay or copy provider content into the report.

Keep affected reads and imports disabled during recovery until all workers and readers
enforce these checks. Preserve account streams, receipts and imported records. Never
restore deleted credentials from a backup to restart sync.

## Trash timer cutover and recovery

Before upgrading or rolling back, pause destructive work across all versions. Prevent
older workers from draining the backlog. A manager rebuild can consume a logged firing
without issuing its command. EHOS also drops an overdue timer during replay when no
job is queued. A rebuild alone cannot establish that cleanup will run.

1. For each open trash period, identify the latest unrestored deletion by record kind,
   record ID and deletion event ID. Derive the deadline from the event timestamp.
   Compare the manager snapshot and timer token, pending Oban job, elapsed events and
   command outcomes. A firing causes the command and carries the deletion ID as its token.
2. Keep future jobs and current queued jobs. Flag missing or mismatched snapshot IDs,
   missing jobs, spent firings without a matching decision and overdue periods without
   a pending cleanup. A legacy snapshot lacking the ID fails closed.
3. Block cutover on unmatched periods until the owner approves recovery. Verify the
   current deletion, full deadline and [file ownership](data-model.md) again before any
   authorized cleanup. Never infer authority from a firing, rewrite events, replay
   destructive projections or resume an incompatible worker.

The synthetic cases in `test/crm_web/trash_period_test.exs` exercise manager replay,
including both failure modes. The [timer workaround](platform-issues.md) protects
pending jobs. It cannot replace a consumed firing.

## Upgrading from the old contract engine

Stop all old CRM nodes and workers before running the migration to engine storage 8 and
auth storage 5. The usual rolling deployment cannot span the table renames in engine
storage 7 and auth storage 4. The migration also updates internal event names and queued
engine workers. CRM event names and payloads stay the same.

Before reopening traffic, verify that the new release starts. Rolling back after new
writes loses client and delegation columns added by the upgrade.

## Company main contact

Only an explicit selection makes an active employee the company's main contact.
A transfer, unlink or trash of either linked record ends the selection permanently.
Restoring a record leaves the company without that contact. Company ownership and
deal contacts are independent. Workflow reads retain their existing fields.

Use the revision from the main contact query with the candidate ID for a selection,
or without a candidate for a clear. The revision covers the selection and both
records' lifecycle and employment events, even a move away and back.
The supplier holds the append lock
before reading either record. Every request, including an accepted key retried
after permission changes, needs the action and unrestricted list and find grants
for both directories.

### Concurrent retries

If two identical selects or clears overlap, one can return 422
`main_contact_revision_is_current` even though the other succeeded. After the
in-flight request finishes, retry once with the same credential, idempotency key
and unchanged body, including the original revision. A duplicate 200 confirms
the original write without appending again. If still stale, reload and review
the current choice before issuing a new command. Never automatically substitute
a fresh revision or key.

EHOS checks the key before the supplier waits for the append lock. A stale
decision bypasses the second check in the append path. Only the dispatcher can
return the original receipt here. It needs to recheck the key after the locked
lookup and before rejecting the command. CRM keeps stale revisions invalid.

### Populated upgrades and recovery

1. Close traffic and pause **all** writers, including jobs, workflows and
   imports. Drain in-flight work and stop old nodes. Keep writers paused through
   migration, startup and replay. Start the new release with the subscription
   runner available and application writers still disabled.
2. Explicitly rebuild the inline projection with
   `EhosContract.Subscription.rebuild(Crm.Repo, "crm.companies:read_model:company_main_contacts")`.
   Confirm the reset succeeded and that this ordered replay completes and returns
   to `running`. First registration starts at the log head, so `running` alone
   can mean existing records are missing. Partial replay supplies no revision.
   Keep traffic closed on failure, correct the cause and repeat the rebuild.
   Never skip an event.
3. Verify known company and employment histories before reopening traffic and
   resuming writers. Legacy events establish eligibility without selecting anyone.

Before the first selection or clear event, a rollback can leave the additive
tables in place. Once either event exists, **recover forward**. The old release
cannot fold a company stream containing either event, even after a clear.
Reverting the migration cannot make that history readable. Keep writers stopped,
deploy compatible code and repeat the rebuild and verification above.

Repeat the full rebuild on every re-upgrade after **any** old writer window.
An old node can still trash a person without clearing the projection. On restart
the subscription can say `running` while the company still links to that person.

### Disposable checks

Run `MIX_TEST_PARTITION=gro73race1 mix test integration/main_contact_race_test.exs`
on a disposable local partition to check committed races and transaction rollback.

For the two-release drill, set `MIX_ENV=test` and use the same fresh
`MIX_TEST_PARTITION=gro73rollback1` in both checkouts. Set `probe` to the absolute
path of the new release's `integration/main_contact_upgrade.exs`. Run each phase
with `mix run "$probe" PHASE` in order. On the pre-feature release create and
migrate the database and run `populate`. On the new release migrate and run
`upgrade`. Back on the old release run `old-writer` without undoing migrations.
Finally run `recover` on the new release. This deliberately exercises the unsafe
writer window with synthetic records only.

## Person ownership

People start unassigned. Company owners, main contacts and opportunity owners
are independent. Editing, moving, trashing or restoring the person preserves
the assignment. Destruction removes the ownership row in the same transaction.

A member claims an active, unassigned person for themselves. Only that member
can release the active person. The supplier reads the ownership row under the
append lock and takes the member ID from the credential. Each attempt needs
the command's unrestricted grant, including retries. Looking up the owner
requires unrestricted grants for both the lookup and `crm.find_person`.
A missing row or incomplete replay returns no record and permits neither write.
A row with a null owner identifies an unassigned person.

Identical requests that overlap can return one success and one ownership
refusal because EHOS checks the key before waiting for the lock. Retry the
unchanged request with the same key and credential after the first finishes.
A duplicate success confirms the original append. A fresh key starts a new
decision and could change an assignment made in the meantime.

### Upgrading populated directories

Close traffic, pause all writers including imports, jobs and workflows, drain
in-flight requests and stop old nodes. Migrate and start the compatible release
with the subscription runner enabled and writers still paused. Explicitly run
`EhosContract.Subscription.rebuild(Crm.Repo, "crm.people:read_model:person_ownership")`.
Confirm the reset, ordered replay through the head and return to `running`.
Verify known records, including unassigned legacy people, before reopening.
If replay fails, keep traffic closed, correct the cause and repeat without
skipping events.

First registration starts at the head. An old writer can also add or destroy
a person without updating ownership while the subscription still says
`running`. Repeat the full rebuild after **every old-writer window**. Before
any ownership event, a rollback can leave the additive table in place.
After the first claim, recover forward even after release. Old code cannot
fold the changed stream and reversing the migration cannot repair it.

Use fresh disposable test partitions for the synthetic checks. Run
`MIX_TEST_PARTITION=gro74race1 mix test integration/person_ownership_race_test.exs`.
For the [two-release drill](#disposable-checks), follow the same phase sequence
with `MIX_TEST_PARTITION=gro74upgrade1`, the release before person ownership,
and the new release's `integration/person_ownership_upgrade.exs` as the probe.

## Workspace directory definitions

The [v1 contract](../lib/crm/contracts/workspace_directory_views.ex) keeps a
publication separate from private preferences. The [validator](../lib/crm/workspace_views/definition.ex)
requires canonical compact JSON with exactly the keys columns, dir, filter, sort
and version, in that order. A null filter means no constraints. A tree follows
the directory bounds and accepts only value-free unknown tests. A recognized
field outside the chosen directory is unavailable. An unknown key is unsafe.

The catalogue orders generated IDs, filters by viewer access before pagination
and returns at most 100 definitions per page, through page 1,000. A restricted
viewer gets the same refusal for an absent ID as for an inaccessible one.
The authenticated [endpoint check](../lib/crm_web/workspace_view_access.ex)
adds this refusal because unscoped authorization lacks query inputs. The query
handlers enforce the dependencies again. API clients keep the original input
for an idempotency key and reload the current authorized state after a duplicate
receipt. EHOS can return that receipt even if the caller changed the input.
See [recovery and retention](#workspace-view-recovery).

## Workspace view recovery

Migrate before starting the new release. The additive table and its author index
are unused by the previous release. Keep them during a code rollback. During a
projection rebuild, reads hide incomplete rows. Use the normal EHOS subscription
rebuild for the [workspace projection](../lib/crm/workspace_views.ex) and check
that it catches up before asking a member to retry. Never edit a row to fix access.

The event log and current projection seal definitions with the workspace member’s
key. Losing editing rights leaves the publication available to permitted viewers.
Withdrawal removes the current row permanently. Erasing the author removes the
author’s rows in the same transaction and destroys access to every historical
definition. Replay skips erased values. The audit trail retains opaque IDs, kind,
revision, action and time. A missing key without recorded erasure needs key-store
investigation before a rebuild.

The [contention test](../integration/workspace_views_race_test.exs) commits
synthetic data. Use a fresh disposable MIX_TEST_PARTITION starting with
`gro91race` and a unique suffix. Run the
[API replay and erasure tests](../test/crm_web/workspace_views_test.exs) on a
separate fresh partition. The [trace check](../integration/search_trace_test.exs)
runs alone because its exporter is global.

## Company account context

Brief and tags share a dedicated subject key per company. The [projection](../lib/crm/companies/account_contexts.ex)
seals them independently of the event store. Editing or clearing leaves earlier versions
recoverable. Trash hides the row and retains the key. Restoring shows the same revisions.
Permanent destruction removes the row immediately and queues erasure. Only successful
erasure makes earlier text unreadable. Audit metadata and numeric rating history remain.
Erasing a person cannot remove text someone typed about them here. The entry warning
and structural checks cannot identify sensitive prose.

### Upgrade and recovery

Pause writes, imports, timers and old workers before the migration. Start the compatible
release with the subscription runner enabled and traffic closed. Register subscriptions
and run `EhosContract.Subscription.rebuild(Crm.Repo, "crm.companies:read_model:account_contexts")`.
A new inline subscription can report running before it has seen old companies.
Wait for running status at the log head and check seeded active, trashed and destroyed
records before reopening traffic. Old active companies start with empty text, empty tags,
no rating and three zero revisions. Repeat the rebuild after any old writer window.
Once a new event exists, roll forward with a compatible reader. An older reader cannot
fold it and an older worker can cancel the new effect. Keep the migration, keys, erasure
records and log together. Rebuilding the projection never requeues missed effects.

Only an unwritten field (revision zero) defaults to empty. An explicit clear stores
an encrypted empty value. Missing or invalid ciphertext hides the entire context
and blocks every account edit, even with a matching revision. The “Unreadable account
context” diagnostic identifies the company and field. Pause traffic, check the event
log and key store, then rebuild as above and verify the affected values and revisions
before resuming. An unknown key version raises a key-store error. Recover the matching
key store and reconcile erasures before replay. Never generate replacement keys or
restore erased keys to make a rebuild pass.

Monitor the Oban events queue for `EhosContract.EffectJob` with effect
`crm.companies:effect:erase_destroyed_account_context`. Alert on growing age, failures,
cancellation or discard before job pruning. Each job has three attempts. Track the job
and destruction event IDs through completion. Keep payloads, bind parameters, request
bodies and query strings out of proxy, database and diagnostic logs. After fixing the
worker or database, retry the original job via `Oban.retry_job/1`. Reconcile destruction
events against subject erasures even for companies with no key. For a missing job,
verify the destroyed event and company, then enqueue the same effect with
`EhosContract.EffectJob.job/3` and the original event ID and application through Oban.
A repeat erasure is harmless. Verify the erasure record, absence of the subject key and
absence of the projection. A completed queue alone cannot establish erasure. Restore
backups in isolation and reconcile later erasures before serving restored history.

Run [the upgrade probe](../integration/account_context_upgrade.exs) with `MIX_ENV=test`
and a fresh partition starting with `gro75upgrade` plus a unique suffix. Migrate the old
release, run `mix run "$probe" populate`, migrate the new one and run
`mix run "$probe" upgrade` against that same database. The [lock and retry checks](../integration/account_context_race_test.exs)
need a separate fresh partition starting with `gro75race` plus a unique suffix.

## Shared field dependencies

Migrate before release and retain the additive tables on rollback. Older releases
cannot open views with [custom columns](phoenix.md#field-settings). Only Companies
and People columns accept `custom:<field UUID>`. Labels, values, custom sorts and
custom filters are excluded. Publication, revision and archive take the append lock.
The [dependency check](../lib/crm/workspace_views.ex) reconciles every current
stream with sealed projections, independent of viewer access. Unreadable or lagging
data blocks archive. Rebuild through EHOS and retry once caught up.

Field administrators with dependency access receive only the requested ID and
blocked or clear status. Lost edit rights can block archive indefinitely. Only
authorized author repair, withdrawal or confirmed author erasure releases a reference.
A missing key cannot prove erasure. The [credentialed tests](../test/crm_web/custom_fields_test.exs)
cover refusal, recovery, concurrent submissions, replay and log redaction.
See [record value recovery](custom-values.md#record-value-recovery) and [reporting recovery](reporting.md).

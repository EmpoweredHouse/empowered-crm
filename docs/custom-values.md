# Custom field values

The record aggregate owns each [typed value](phoenix.md#record-values). A
definition revision never rewrites an earlier value. A write compares the
definition version, field revision and record lifecycle revision together
under the append lock. The [projections](../lib/crm/custom_values/store.ex)
keep their own lifecycle row outside the field UUID namespace. This lets a
record with no entered values reject a stale form after trash and restore.
The record contracts govern stored values and supersede the earlier pending
value note in the field definition contract. [Recovery](#record-value-recovery)
covers retention and erasure.

## Record value recovery

Drain traffic and stop old writers and effect workers before migration. Keep the
service closed while registering the new subscriptions. On an existing log,
rebuild both projections of each kind with `EhosContract.Subscription.rebuild/2`
as in the [upgrade probe](../integration/custom_values_upgrade.exs). Wait for
each subscription to reach running and catch up before allowing commands.
Existing records start with no inferred values. Replay advances lifecycle on
deletion and restoration and preserves each field revision. Repeat after any
old writer window. Once value events exist, an old release cannot safely serve
or replay that log. Retain the additive tables and roll forward.

Replacement, clearing and definition archival retain sealed history potentially
indefinitely. Trash hides values while retaining keys. Destruction immediately
removes both projections and queues durable erasure. Person values share the
person key. Company and opportunity values have separate subjects named
`company_custom_values` and `opportunity_custom_values`. Company account context
erasure is independent. Check each destroyed record against its erasure marker,
absent key and absent rows in both projections, including subjects with no values.
Retry failed EHOS effect jobs through Oban. Redelivery is idempotent. For missing
jobs, follow the [account context recovery procedure](operations.md) with the owning effect and
original destruction event. Reconcile all erasures made since a backup before
reopening a restore. Never recreate an erased key.

Direct subject erasure also removes the lifecycle rows, even when EHOS returns
`:no_data`. The record can still move through trash, restoration and destruction.
These transitions leave the values unavailable. A missing lifecycle row is safe
only when EHOS confirms erasure of that record’s value subject and the projection
has no remaining rows for it. The [direct erasure test](../integration/custom_values_erasure_test.exs)
uses a fresh test partition beginning with `gro241erase` and retains its database.

Treat unreadable data as unavailable. Isolate the affected records, verify the
matching event log, key store and erasure ledger, then rebuild from intact events.
Verify current and historical revisions against the surviving records. Protect
request bodies, bind parameters, traces and diagnostics from capture.

For the upgrade probe, use a fresh test partition beginning with `gro241upgrade`.
Run the probe with `mix run` and argument `populate` on the migrated parent, then
migrate the new code and run it with `upgrade` in the same partition. The
[committed races](../integration/custom_values_race_test.exs) require a separate
fresh partition beginning with `gro241race`. Both probes retain their databases.

## Replaying a calculation

A formula reads the active reviewed version for one company or opportunity.
It retains native units. Only confirmed bookings use [reporting conversion](reporting.md).
A missing contract start makes an annual parameter unavailable. A missing
or cleared input is unknown when evaluated. Zero is a known value.
All dependencies need current access, including unselected branches. Replay
also requires history access for record values. Erasure, a changed view
revision or an unverifiable source withholds the entire explanation.

Use the signed-in [contract call](../lib/crm_web/contract_call.ex) on every
open, reconnect and page request. Table and linked preview actions carry
the shared view ID. Recheck the displayed revision against the current view
in the same consistent read before showing a result. A cursor travels only
with its original reference. Each page carries the full result once.
Clear the display on a refusal or absent row. Keep references out of links,
saved views, logs, traces and persistent browser state.

### Checking a result on a record

On a company or opportunity, choose **Explain** beside an eligible calculation.
The current result refreshes while open. A confirmed booking contributes once
to the full company total even when the lines span several pages. **Next lines**
holds the original snapshot. A missing rate withholds the full total.

**Show reference** rechecks the snapshot and selects its private reference for
manual copying. Keep it private. To compare a correction, open the same
calculation on the same record as the same reader, paste the reference and
choose **Replay result**. **Current result** returns to the latest data.
Replaying or paging never extends the displayed expiry. Closing or reconnecting
discards the selection. If unavailable, check the current grants, source
versions and expiry before trying again. An expired reference cannot be renewed.

The [panel](../lib/crm_web/live/explanation_panel.ex) requires an explicit scope.
A linked company supplies the surface, view ID, displayed revision and metric
ID together. A changed revision requires reopening the view. The
[LiveView checks](../test/crm_web/live/explanation_panel_test.exs) cover refusal
and recovery. Run `mix test integration/explanation_browser_test.exs` alone
after building assets with Playwright and Chromium available for the keyboard,
layout and reconnect checks.

### Checking a result in a directory

In a shared Companies table, choose **Explain** in the row actions. The
calculation opens above the table. Closing it returns focus to the same
action. Opening the company name instead shows a preview. A shared preview
offers only columns eligible for both table and detail. A table reference
does not work in a preview, or on a direct record page. In Opportunities,
**Preview calculations** opens the record’s detail calculations without
leaving the list.

If a metric becomes unavailable, the shared view pauses. The author can
open Companies afresh, review the replacement columns and filters, and
confirm **Replace with current view**. Readers must reopen the new revision.
Removing an explanation grant alone leaves separately authorized cells and
totals intact.

The [Companies table](../lib/crm_web/live/companies_live.ex) binds each
action to a displayed row and the verified shared columns. Keep this action
separate from row navigation and selection when changing the table renderer.
[Directory refresh](../lib/crm_web/live/directory_list.ex) clears a selection
when the row leaves the page or the summary changes. Calculation references
stay in the panel, outside cell data, traversal and summary identity. Formula
results are available only on demand. They add no sort, filter, grouping
or total. The [reconciliation example](../test/crm_web/explanations_test.exs)
checks the native currencies and known subtotal across two pages before and
after a local rate import.

### Operating the reference keys

Issuance and replay are off by default. Before enabling them, verify that
the entire HTTP path suppresses raw query strings, request parameters and
response bodies, including failed requests. Set `CRM_EXPLANATION_LOGS_REDACTED`
to `true` only after that check. Provision identical settings on every node
through the release environment. Use a unique stable
`CRM_EXPLANATION_INSTALLATION` per installation and a dedicated
`CRM_EXPLANATION_KEYS` secret containing comma-separated
`id:base64` pairs. Each ID uses 1–32 ASCII letters, digits, underscores or
hyphens. Generate 32 independent random bytes per key. Never reuse IDs,
session keys or vault material. Set `CRM_EXPLANATION_ISSUER` to one ID.

Roll out the expanded ring first, then switch the issuer across nodes.
Other keys only decrypt. Retain them and the v1 evaluator for 12 UTC
calendar months from last issuance. Expiry clamps to the last day of a
shorter month. To revoke early, remove the key and restart every node,
draining nodes with stale settings. Old references then fail immediately.
After recovery verify the original event positions and identities, policy
and observation histories, seals and erasure ledger before serving traffic.
A rebuild may change ciphertext. Never replace a missing revision with
another one. The [committed race](../integration/explanations_race_test.exs)
uses a fresh disposable test partition starting with `gro245race`.

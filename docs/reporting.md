# Reporting currency and ECB recovery

In Settings, open **Reporting currency**. Grant the reporting administrator the
write action and separately grant the status query for the page. A member with
only the read grant sees the choice and publication status. Neither grant
provides access to opportunities or other customer records. A stale save reloads
the current revision. Review it before submitting again. For API retries reuse
the key only with identical input.

[Policy one](../lib/crm/contracts/reporting_currency.ex) governs precision,
supported currencies and corrections. Enter both amount and currency, or leave
both blank. Pipeline cards keep the original amount. The board is a forecast.
It confers no confirmation, activates no metric and counts no booked value.
A missing amount or quote withholds the affected total. An unset choice
withholds reporting totals. Blank amounts count as neither currencies nor
conversions. Same-currency lines require no table. The board distinguishes
missing amounts, missing rates, unsupported codes and out-of-range values.
Only totals with a supported foreign amount show publication warnings.

An open board rechecks grants and recalculates every 15 seconds and on
reconnect. Losing reporting access removes totals. Losing pipeline access
removes cards. On reconnect, the board restores a draft only for its
original editor with current create access. Both the board and table check
the editor again on save and discard the form if the editor changed.
Historical explanations retain the delay and failure flags at calculation
time and require current access to the underlying records.

The [schedule](../config/config.exs) runs in UTC, with extra attempts around
publication. The worker allows four attempts per job and twenty seconds per
attempt. Only the public daily XML host in [the manifest](../ehos.yaml) needs
egress. The [parser](../lib/crm/reporting/feed.ex) bounds the response at 32 KiB,
rejects unexpected XML and limits the table to 64 distinct quotes. A failed
job and a delayed publication are independent. Refresh failure reflects the
latest retained Oban attempt. At 18:00 Berlin time on a TARGET business day,
an older publication triggers a warning. A delayed table remains usable.
The [calendar](../lib/crm/reporting/calendar.ex) assumes current EU summer time
rules. Review it if those rules or TARGET closures change.

If refresh fails, check the default queue, Oban attempts, proxy access, TLS,
clock and ECB publication date. Keep the last good observation. Let the next
job retry and use **Refresh status** to verify recovery. Investigate repeated
overlapping requests or a changed feed format. Never patch quotes, change
prior events or combine publications. Only an accepted correction advances
the pointer for the same date.

For projection recovery, pause refreshes, rebuild both reporting read models
through EHOS and verify their subscriptions are current. Compare the latest
observation ID, date and digest to the recorded evidence and verify the setting
revision before resuming. Replay never fetches rates. Preserve only server-side
pins for subsequent pages and historical explanations. Restart pagination
after a changed input or grant. A removed source blocks explanation.
[Replaying a calculation](custom-values.md#replaying-a-calculation) describes
how to check the original rate and publication after a correction.
See the [recovery and
credential tests](../test/crm/reporting_test.exs).

## Decisions

The [importer](../lib/crm/reporting/import.ex) registers a request before HTTP
and asks caches to revalidate. A later request supersedes a slower one even
across workers. Under the event store lock, a validated repeat advances the
last accepted fetch time without appending an event. Failed requests leave
the last valid table intact. Request coordination survives projection rebuilds.

A digest identifies content. Using it alone for uniqueness would discard a
valid return to 4.20 after 4.25. For the same publication date each correction
uses the previous observation ID and the new digest for idempotency. The
[migration](../priv/repo/migrations/20261214160000_order_ecb_fetches.exs)
preserves existing observations and removes digest uniqueness. Once a digest
recurs, restoring that constraint fails safely. Roll forward in that case.

## Accepted orders and annualized booking value

[The booking contract](../lib/crm/contracts/bookings.ex) defines the permanent
source number, exact terms, access and arithmetic. Confirm an order only when the
organization has agreed on a register and can supply its unique nonpersonal
number. There is no import, generated order number or historical backfill.
Existing opportunities start with no orders. The open forecast and annual
revenue stay independent. A confirmation remains eligible after delivery ends.

[Company entry and plan review](phoenix.md#accepted-orders) use separate
permissions. A missing annual plan is recorded as revision zero. Adding a plan
later leaves that order incomplete until a reviewed correction. A local quote
correction can change the current reporting result. A new annual plan alone
cannot change an existing order. The server pins the observation, policy,
metric and source versions for each calculation. The company table reads
membership, custom values and ABV together in one repeatable-read transaction.
Writers retain the append lock for their decisions. Readers never take it.

On an event or periodic refresh, changed order ownership or evidence, linked
source lifecycle or attribution, active metric, reporting policy or business
date returns the reader to page one. The check covers orders beyond the visible
rows, so a transfer cannot count twice across pages. A publication or refresh
status change matters once a page has used conversion. Domestic amounts stay
visible across ECB delays and retries. Access is checked again independently.
Loss of access clears the data.

Unknown means no eligible orders. A confirmed zero is known. Incomplete means
an input or exact arithmetic is missing. Unavailable means the reader, source,
link or evidence cannot be verified. Only a known result includes a total.
Trash hides the order. Restore both sources and review the link again. Editing
a link leaves attribution in place until an explicit correction or withdrawal.
Permanent destruction of a current opportunity can leave the company result
unavailable permanently. Neither an earlier revision nor a new number repairs it.

### Company groups and footer

The [company table](../lib/crm_web/company_table.ex) checks the current view
and its columns on every load. Revenue and ABV each need their own direct,
unrestricted member grant and all source reads specified in the
[company](../lib/crm/contracts/companies.ex) and booking contracts. A visible
ABV cell alone grants no aggregate. Its current metric must also allow summing.
Trash has no ABV. Each standalone API request checks its grants and has its
own snapshot. It accepts no view identifier or continuation token.

Both reads use the [directory selection](data-model.md#directory-filters)
before pagination. The footer covers every match once. Groups use one owner,
ICP value or direct industry per company, with a separate unassigned group.
An active industry includes archived descendants. A filter naming an archived
industry pauses until restored or repaired. Invalid filters, lost authority
or uncertain integrity suppress the affected counts and amounts together.
A valid empty selection has a zero count and unknown ABV.

Revenue stays in original currencies. ABV retains every calculable native line
even when a quote is missing. Each reporting conversion rounds once per line
to the nearest millionth, ties to even. Only complete companies enter a known
subtotal. Partial coverage withholds the full sum. Proven destruction of a
current source counts as incomplete and never restores an earlier amount.
An overflowing currency bucket is withheld independently.

The page, cells and summaries share the same transaction. The server restarts
at page one when the matching companies, their order, revenue, group assignments,
tree, view or grants change, as well as for the order and rate changes above.
A rename or domain edit that leaves these unchanged keeps the current page.
Background refresh keeps an open filter draft separate from applied criteria,
including through a page reset. When a booking or currency change reaches the
table before the next refresh, the [directory controller](../lib/crm_web/live/directory_list.ex)
revalidates the open editor and processes the first edit, Apply or Cancel once.
A valid Apply goes straight to the filtered first page. Invalid input stays
editable. The refresh never resubmits a command. A changed view or unavailable draft field or
industry clears the draft. No totals are stored. The [credential tests](../test/crm_web/company_totals_test.exs) cover
coverage and arithmetic. Run the [committed navigation test](../integration/company_totals_race_test.exs)
in a fresh disposable test partition beginning with `gro81race`.

### Booking recovery

Pause writes, readers and workers before recovery. Apply the additive migration
before starting the new release. Preserve the event log, vault keys and erasure
records together. Recover subsequent erasures before serving restored backups.
Rebuild the booking register and annual benchmark subscriptions through EHOS in
event order, after the source and reporting projections are current. No rebuild
contacts a register or fetches exchange rates. Verify both subscriptions are
running, compare the highest revision and source ownership with each stream,
and verify each benchmark against its recorded year and revision.

Check failed and discarded effect jobs against every destruction event. Requeue
failed deliveries through Oban. For each affected original revision require an
erasure marker, no subject key and no sealed projection payload. A missing key
alone is insufficient. Verify unaffected replacements still open and erased heads
stay reserved. Keep reads closed on discrepancies. Never regenerate a key or
edit projected rows. [Committed race and replay checks](../integration/bookings_race_test.exs)
require a fresh disposable test partition beginning with `gro72race`.

### Decisions

Each accepted replacement owns a separate evidence key. Sharing the original
key would erase a valid transfer when its first company is destroyed. Looking
up only the latest attribution would leave old evidence readable. The register
retains immutable ownership metadata for each revision and resolves the highest
revision against the event stream even when its payload is gone. Encrypted
superseded and withdrawn evidence can persist indefinitely until erasure.

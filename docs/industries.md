# Industry directory

Settings → Industries shows one installation-wide tree, initially empty at version zero.
Use business labels only. Names remain in event history after archival. The
[contract](../lib/crm/contracts/industries.ex) sets the size, depth and naming limits.
Sibling comparisons trim, normalize to Unicode NFC and lowercase. An archived sibling
still reserves its name and counts toward both limits. Moving a branch moves all its
descendants, including those hidden by the active-only list.

A direct tree read grant lets a member browse and search. Each change needs its own
direct administrator grant. Losing the session clears the editor on the next interaction
or access check. Sign in again and reopen the directory to recover. If another administrator
changes any branch, review the refreshed tree and submit again. An archive confirmation
only covers the active entries shown for that version. Company and saved view counts are
unavailable in this directory. The tree grants no access to those records.

Enable **Show archived** to recover a branch. Restore its root first, then each desired
child in order. Rename, move, archive and restore preserve IDs, so consumers can resolve
old references and exclude archived IDs from new choices. Rebuilding the transactional
projection replays the affected IDs recorded at each archive. The
[API tests](../test/crm/industry_api_test.exs) compare the entire rebuilt tree with
the original. No company data or existing events are rewritten.

## Company qualification

Each company starts with unknown ICP, employee count and industry. No and zero
are known values. Clear a field to return it to unknown. Employee counts are
whole numbers in the nonnegative signed 64-bit range. [Qualification](../lib/crm/companies/qualifications.ex)
requires a direct unrestricted member grant for the batch read plus company
list and find. Each write also requires its own grant and company edit.
Without the tree read grant both the industry ID and its revision stay hidden.

Each form checks its own revision and the lifecycle revision under the append
lock. Trash and restore each advance the latter. An industry selection also
checks the reviewed directory version and active node. After a conflict,
compare the current value and reload before resubmitting. A qualification
change during an order review leaves authorized draft lines in place and
requires fresh confirmation. An identical successful retry checks access
again and returns the original receipt. Changed input requires a new key.

Industry filters use the current authorized tree. An active
parent includes retained assignments to archived descendants once. A direct
archived filter pauses a saved view until restoration or confirmed repair.
Private views store the selected ID encrypted. Shared views can express only
unknown conditions. The [unpaged selection](../lib/crm/companies/page_companies.ex)
applies state, search and the complete predicate in one snapshot before sort
and pagination. The page response stays unchanged. A separate ordered query
reads up to 100 distinct company IDs at a time.

### Recovery

Drain traffic and stop old writers before migrating. Register subscriptions
and rebuild `crm.companies:read_model:company_qualifications` with
`EhosContract.Subscription.rebuild/2` on an existing log. Wait for running
status and verify every surviving company has a projection before reopening.
Repeat after any old writer window. A missing projection is unavailable.
Replay derives revisions and values from company events alone, including
earlier additions and lifecycle transitions. Destruction removes current
rows. Previous values and industry IDs remain in event history. Retain the
additive table and roll forward once new events exist. Run the
[committed races and replay](../integration/qualifications_race_test.exs)
in a fresh test partition beginning with `gro71race`.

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

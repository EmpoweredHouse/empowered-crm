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
withholds reporting totals. Same-currency lines require no table.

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
clock and ECB publication date. Check for feed format changes or a reverted
correction. Keep the last good observation. Let the next job retry and use
**Refresh status** to verify recovery. Escalate a superseded digest or a
changed feed format for review. Never patch quotes, change prior events or
combine publications. Only an accepted correction advances the pointer for
the same date.

For projection recovery, pause refreshes, rebuild both reporting read models
through EHOS and verify their subscriptions are current. Compare the latest
observation ID, date and digest to the recorded evidence and verify the setting
revision before resuming. Replay never fetches rates. Preserve only server-side
pins for subsequent pages and historical explanations. Reload after a changed
input or grant. A removed source blocks explanation. See the [recovery and
credential tests](../test/crm/reporting_test.exs).

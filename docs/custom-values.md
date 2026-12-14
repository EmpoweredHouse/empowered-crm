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

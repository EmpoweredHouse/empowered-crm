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
  organization's and personal accounts, with `Mail.Read`, `Calendars.Read`, `User.Read`,
  `offline_access` and the redirect `…/callback/microsoft`. In development, give them as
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

A new connection can import another copy of an older item under the new choices.
Matching an address does not establish a provider identity across sync periods.
Keep rollout on hold until the treatment of those copies is resolved.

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
